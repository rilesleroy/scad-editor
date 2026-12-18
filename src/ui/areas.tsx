// Blender-style areas: the window is a tree of splits whose leaves are areas, each showing one
// editor type (code, 3D view, files, chat …) chosen from its header. Workspaces are saved layouts.
import { signal } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { useRef } from 'preact/hooks'
import { track } from './usage'

export type Leaf = { kind: 'area'; id: string; type: string }
export type Split = { kind: 'split'; id: string; dir: 'row' | 'col'; ratio: number; a: Node; b: Node }
export type Node = Leaf | Split
export type Workspace = { id: string; label: string; root: Node }

/** An editor type an area can show. `single`: only one area at a time may show it. */
export type AreaDef = {
  label: string
  icon: string
  render: (leaf: Leaf) => ComponentChildren
  header?: (leaf: Leaf) => ComponentChildren
  single?: boolean
}

const defs = new Map<string, AreaDef>()
export const defineArea = (type: string, def: AreaDef) => { defs.set(type, def) }
export const areaTypes = () => [...defs.entries()]

let n = 0
const uid = () => `a${Date.now().toString(36)}${(n++).toString(36)}`
const leaf = (type: string): Leaf => ({ kind: 'area', id: uid(), type })
const split = (dir: Split['dir'], ratio: number, a: Node, b: Node): Split => ({ kind: 'split', id: uid(), dir, ratio, a, b })

// --- workspaces ------------------------------------------------------------------------

const PRESETS: () => Workspace[] = () => [
  {
    // CAD default: code and 3D view side-by-side (the agent lives in the right sidebar)
    id: 'modeling', label: 'Modeling',
    root: split('row', 0.5, leaf('editor'), leaf('viewport')),
  },
  {
    // a denser CAD workspace: code beside the model, Parts under the viewport
    id: 'design', label: 'Design',
    root: split('row', 0.62, leaf('editor'), split('col', 0.72, leaf('viewport'), leaf('parts'))),
  },
  {
    id: 'electronics', label: 'Electronics',
    root: split('row', 0.5, split('col', 0.56, leaf('pcb'), leaf('schematic')),
      split('row', 0.52, split('col', 0.5, leaf('editor'), leaf('circuit')), split('col', 0.6, leaf('boardchecks'), leaf('calculators')))),
  },
  {
    id: 'analysis', label: 'Analysis',
    root: split('row', 0.62, split('col', 0.68, leaf('viewport'), leaf('parts')), split('col', 0.6, leaf('analysis'), leaf('editor'))),
  },
  {
    // Blender's Shading: the model in a material-preview look beside its materials
    id: 'shading', label: 'Shading',
    root: split('row', 0.32, leaf('editor'), split('row', 0.68, leafWith('viewport', 'pbr'), leaf('materials'))),
  },
]

/** Per-area view hints, keyed by area id: which view a quad viewport starts in, or a look ('pbr'). */
export const areaHints = new Map<string, string>()
function leafWith(type: string, hint: string): Leaf {
  const l = leaf(type)
  areaHints.set(l.id, hint)
  return l
}

// --- workspace persistence & migration ------------------------------------------------
// Workspaces persist under scad.workspaces.v3. Legacy v2 files (which could carry an agent
// area leaf) are read as a fallback, migrated, and persisted as v3 — the v2 key is never
// written or deleted.
const STORE = 'scad.workspaces.v3'
const LEGACY_STORE = 'scad.workspaces.v2'
export type WorkspaceStore = Pick<Storage, 'getItem' | 'setItem'>
const noStore: WorkspaceStore = { getItem: () => null, setItem: () => {} }
const defaultStore = (): WorkspaceStore => { try { return typeof localStorage !== 'undefined' ? localStorage : noStore } catch { return noStore } }

/** Remove every `agent` area leaf, collapsing splits that lose a child. Returns null when a
 *  whole subtree was agent-only. Other leaves (ids, types, ratios, hints) are untouched. */
export function pruneAgentLeaves(node: Node): Node | null {
  if (node.kind === 'area') return node.type === 'agent' ? null : node
  const a = pruneAgentLeaves(node.a), b = pruneAgentLeaves(node.b)
  if (!a) return b
  if (!b) return a
  return a === node.a && b === node.b ? node : { ...node, a, b }
}

const hasAgent = (node: Node): boolean =>
  node.kind === 'area' ? node.type === 'agent' : hasAgent(node.a) || hasAgent(node.b)

/** Migrate one workspace root: drop agent leaves; an all-agent workspace falls back to its
 *  preset root, or to a plain viewport when no preset exists. */
export function migrateRoot(root: Node | null, fallback?: Node): Node {
  return (root ? pruneAgentLeaves(root) : null) ?? fallback ?? leaf('viewport')
}

export function migrateSaved(raw: { spaces: Workspace[]; active: string }): { spaces: Workspace[]; active: string } {
  const byId = new Map(PRESETS().map(p => [p.id, p]))
  const spaces = raw.spaces.map(s => ({ ...s, root: migrateRoot(s.root, byId.get(s.id)?.root) }))
  const active = raw.active && spaces.some(s => s.id === raw.active) ? raw.active : spaces[0]?.id ?? 'modeling'
  return { spaces, active }
}

export function loadSpaces(store: WorkspaceStore = defaultStore()): { spaces: Workspace[]; active: string } {
  const read = (key: string): { spaces: Workspace[]; active: string } | null => {
    try {
      const v = JSON.parse(store.getItem(key) ?? '')
      return v && Array.isArray(v.spaces) && v.spaces.length ? v : null
    } catch { return null }
  }
  const merged = (raw: { spaces: Workspace[]; active: string }) => {
    // hints travel with their leaves so a reload keeps quad views oriented
    for (const s of raw.spaces) walk(s.root, l => {
      if (l.kind === 'area' && (l as Leaf & { hint?: string }).hint) areaHints.set(l.id, (l as Leaf & { hint: string }).hint)
    })
    // presets added since the layouts were saved
    const have = new Set(raw.spaces.map(s => s.id))
    const spaces = [...raw.spaces, ...PRESETS().filter(p => !have.has(p.id))]
    const active = raw.active && spaces.some(s => s.id === raw.active) ? raw.active : raw.spaces[0]?.id ?? 'modeling'
    return { spaces, active }
  }
  let raw = read(STORE)
  let migrated = false
  if (raw && raw.spaces.some(s => hasAgent(s.root))) { raw = migrateSaved(raw); migrated = true } // defensive: never leave an agent leaf
  if (!raw) {
    const legacy = read(LEGACY_STORE)
    if (legacy) { raw = migrateSaved(legacy); migrated = true }
  }
  if (!raw) return { spaces: PRESETS(), active: 'modeling' }
  const out = merged(raw)
  if (migrated) persistSpaces(out, store) // persist the cleaned v3 once
  return out
}
const initial = loadSpaces()
export const workspaces = signal<Workspace[]>(initial.spaces)
export const activeId = signal<string>(initial.active)
/** Area shown alone (Ctrl-Space), or null. */
export const maximized = signal<string | null>(null)
/** The area under the pointer: keyboard shortcuts act on it, like in Blender. */
export const hovered = signal<string | null>(null)

function persistSpaces(data: { spaces: Workspace[]; active: string }, store: WorkspaceStore = defaultStore()) {
  const withHints = (node: Node): Node => node.kind === 'area'
    ? { ...node, ...(areaHints.has(node.id) ? { hint: areaHints.get(node.id) } : {}) }
    : { ...node, a: withHints(node.a), b: withHints(node.b) }
  try {
    store.setItem(STORE, JSON.stringify({ spaces: data.spaces.map(s => ({ ...s, root: withHints(s.root) })), active: data.active }))
  } catch { /* private mode */ }
}
function persist(store: WorkspaceStore = defaultStore()) { persistSpaces({ spaces: workspaces.value, active: activeId.value }, store) }

export const active = () => workspaces.value.find(s => s.id === activeId.value) ?? workspaces.value[0]

export function setWorkspace(id: string) {
  if (id !== activeId.value) track(`workspace:${id}`)
  activeId.value = id
  maximized.value = null
  persist()
}

/** Put a workspace back to its preset layout. */
export function resetWorkspace(id = activeId.value) {
  const preset = PRESETS().find(s => s.id === id)
  if (!preset) return
  workspaces.value = workspaces.value.map(s => (s.id === id ? preset : s))
  maximized.value = null
  persist()
}

// --- tree edits (immutable, by id) ---------------------------------------------------------

function walk(node: Node, f: (n: Node) => void) {
  f(node)
  if (node.kind === 'split') { walk(node.a, f); walk(node.b, f) }
}

function map(node: Node, id: string, f: (n: Node) => Node): Node {
  if (node.id === id) return f(node)
  if (node.kind === 'area') return node
  const a = map(node.a, id, f), b = map(node.b, id, f)
  return a === node.a && b === node.b ? node : { ...node, a, b }
}

function update(f: (root: Node) => Node) {
  const ws = active()
  const root = f(ws.root)
  if (root === ws.root) return
  workspaces.value = workspaces.value.map(s => (s.id === ws.id ? { ...s, root } : s))
  persist()
}

export const findAreas = (type: string) => {
  const out: Leaf[] = []
  walk(active().root, x => { if (x.kind === 'area' && x.type === type) out.push(x) })
  return out
}

export function setType(id: string, type: string) {
  track(`area-type:${type}`)
  update(root => map(root, id, l => ({ ...(l as Leaf), type })))
}

/** Split an area in two; the new half shows the same type (or `type`). */
export function splitArea(id: string, dir: Split['dir'], type?: string) {
  track('area:split')
  maximized.value = null // the new half has to be visible
  update(root => map(root, id, l => {
    const t = type ?? (defs.get((l as Leaf).type)?.single ? 'viewport' : (l as Leaf).type)
    return split(dir, 0.5, l, leaf(t))
  }))
}

/** Close an area: its sibling takes the space. */
export function closeArea(id: string) {
  if (maximized.value === id) maximized.value = null
  update(root => {
    if (root.id === id) return root // the last area stays
    const drop = (node: Node): Node => {
      if (node.kind === 'area') return node
      if (node.a.id === id) return node.b
      if (node.b.id === id) return node.a
      const a = drop(node.a), b = drop(node.b)
      return a === node.a && b === node.b ? node : { ...node, a, b }
    }
    return drop(root)
  })
}

export function setRatio(id: string, ratio: number) {
  update(root => map(root, id, s => ({ ...(s as Split), ratio: Math.min(0.95, Math.max(0.05, ratio)) })))
}

/** Show an area of `type` beside the layout (on the right), or close it if one is open. */
export function toggleArea(type: string, ratio = 0.74) {
  const open = findAreas(type)
  if (open.length) { open.forEach(l => closeArea(l.id)); return }
  maximized.value = null
  update(root => split('row', ratio, root, leaf(type)))
}

export function toggleMaximize(id = hovered.value) {
  if (!id) return
  maximized.value = maximized.value === id ? null : id
}

// --- rendering ---------------------------------------------------------------------------

type Rect = { x: number; y: number; w: number; h: number } // fractions of the window's area space

/** Where each area and divider sits. Areas render flat, keyed by id under one parent, so splitting,
 *  closing, maximizing or opening Chat moves them without remounting (editor undo, 3D cameras and
 *  drafts survive). */
function place(node: Node, r: Rect, leaves: { leaf: Leaf; r: Rect }[], dividers: { split: Split; r: Rect }[]) {
  if (node.kind === 'area') { leaves.push({ leaf: node, r }); return }
  dividers.push({ split: node, r })
  if (node.dir === 'row') {
    const w = r.w * node.ratio
    place(node.a, { ...r, w }, leaves, dividers)
    place(node.b, { ...r, x: r.x + w, w: r.w - w }, leaves, dividers)
  } else {
    const h = r.h * node.ratio
    place(node.a, { ...r, h }, leaves, dividers)
    place(node.b, { ...r, y: r.y + h, h: r.h - h }, leaves, dividers)
  }
}

const pct = (v: number) => `${v * 100}%`
const FULL: Rect = { x: 0, y: 0, w: 1, h: 1 }

/** Whether an area with this id and type exists in any workspace (other workspaces keep theirs alive). */
export function leafExists(id: string, type?: string) {
  let found = false
  for (const s of workspaces.value) walk(s.root, n => { if (n.id === id && n.kind === 'area' && (!type || n.type === type)) found = true })
  return found
}

export function Areas() {
  const ws = active()
  const max = maximized.value
  const leaves: { leaf: Leaf; r: Rect }[] = [], dividers: { split: Split; r: Rect }[] = []
  place(ws.root, FULL, leaves, dividers)
  const box = useRef<HTMLDivElement>(null)
  return (
    <div class={`areas ${max ? 'has-max' : ''}`} ref={box}>
      {leaves.map(({ leaf: l, r }) => {
        const rr = max === l.id ? FULL : r
        // a maximized area hides the others rather than unmounting them
        return (
          <div key={l.id} class="area-slot" style={{ left: pct(rr.x), top: pct(rr.y), width: pct(rr.w), height: pct(rr.h), display: max && max !== l.id ? 'none' : undefined }}>
            <AreaView leaf={l} />
          </div>
        )
      })}
      {!max && dividers.map(({ split: d, r }) => <Divider key={d.id} node={d} r={r} box={box} />)}
    </div>
  )
}

function Divider({ node, r, box }: { node: Split; r: Rect; box: { current: HTMLDivElement | null } }) {
  const row = node.dir === 'row'
  const down = (e: PointerEvent) => {
    if (e.button !== 0) return
    const el = e.currentTarget as HTMLElement
    const b = box.current!.getBoundingClientRect()
    el.setPointerCapture(e.pointerId)
    document.body.classList.add('dragging', `dragging-${node.dir}`)
    const move = (m: PointerEvent) => setRatio(node.id, row ? ((m.clientX - b.left) / b.width - r.x) / r.w : ((m.clientY - b.top) / b.height - r.y) / r.h)
    const up = () => {
      el.removeEventListener('pointermove', move)
      for (const ev of ['pointerup', 'pointercancel', 'lostpointercapture']) el.removeEventListener(ev, up)
      document.body.classList.remove('dragging', `dragging-${node.dir}`)
    }
    el.addEventListener('pointermove', move)
    // a cancelled drag (context menu, OS gesture) must not leave the editor and 3D views unclickable
    for (const ev of ['pointerup', 'pointercancel', 'lostpointercapture']) el.addEventListener(ev, up)
  }
  const at = row ? { left: pct(r.x + r.w * node.ratio), top: pct(r.y), height: pct(r.h) } : { top: pct(r.y + r.h * node.ratio), left: pct(r.x), width: pct(r.w) }
  const key = (e: KeyboardEvent) => {
    const step = e.shiftKey ? 0.1 : 0.02
    const d = { ArrowLeft: -step, ArrowUp: -step, ArrowRight: step, ArrowDown: step }[e.key]
    if (d === undefined) return
    e.preventDefault()
    setRatio(node.id, node.ratio + d)
  }
  // double-click evens the split out; arrow keys move it
  return (
    <div class={`divider divider-${node.dir}`} style={at} onPointerDown={down} onDblClick={() => setRatio(node.id, 0.5)}
      role="separator" tabIndex={0} aria-orientation={row ? 'vertical' : 'horizontal'} aria-valuenow={Math.round(node.ratio * 100)}
      aria-valuemin={5} aria-valuemax={95} aria-label="resize areas" onKeyDown={key} />
  )
}

function AreaView({ leaf: l }: { leaf: Leaf }) {
  const def = defs.get(l.type)
  const taken = def?.single && findAreas(l.type)[0]?.id !== l.id
  const menu = useRef<HTMLDetailsElement>(null)
  const act = (f: () => void) => () => { f(); if (menu.current) menu.current.open = false }
  // like any menu: a click elsewhere or Escape closes it
  const toggled = () => {
    const d = menu.current
    if (!d?.open) return
    const away = (e: Event) => {
      if (e instanceof KeyboardEvent ? e.key === 'Escape' : !d.contains(e.target as globalThis.Node)) {
        d.open = false
        removeEventListener('pointerdown', away, true)
        removeEventListener('keydown', away, true)
      }
    }
    addEventListener('pointerdown', away, true)
    addEventListener('keydown', away, true)
  }
  return (
    <section class={`area area-${l.type} ${maximized.value === l.id ? 'is-max' : ''}`} onPointerEnter={() => { hovered.value = l.id }}
      onPointerLeave={() => { if (hovered.value === l.id) hovered.value = null }}>
      <header class="area-head">
        <label class="area-type" title="editor type">
          <span class="area-icon" aria-hidden="true">{def?.icon ?? '?'}</span>
          <select value={l.type} aria-label="editor type" onChange={e => setType(l.id, (e.target as HTMLSelectElement).value)}>
            {areaTypes().map(([t, d]) => <option key={t} value={t}>{d.label}</option>)}
          </select>
        </label>
        <div class="area-tools">{!taken && def?.header?.(l)}</div>
        <details class="area-menu" ref={menu} onToggle={toggled}>
          <summary title="area options" aria-label="area options">⋮</summary>
          <div class="menu">
            <button onClick={act(() => splitArea(l.id, 'row'))}>Split vertically</button>
            <button onClick={act(() => splitArea(l.id, 'col'))}>Split horizontally</button>
            <button onClick={act(() => toggleMaximize(l.id))}>{maximized.value === l.id ? 'Restore' : 'Maximize'} <kbd>Ctrl Space</kbd></button>
            <button onClick={act(() => closeArea(l.id))} disabled={active().root.id === l.id}>Close area</button>
          </div>
        </details>
      </header>
      <div class="area-body">
        {!def ? <div class="empty">Unknown area type “{l.type}”.</div>
          : taken ? (
            <div class="empty">
              {def.label} is open in another area.{' '}
              <button onClick={() => { const other = findAreas(l.type)[0]; setType(other.id, 'viewport'); setType(l.id, l.type) }}>Move it here</button>
            </div>
          ) : def.render(l)}
      </div>
    </section>
  )
}
