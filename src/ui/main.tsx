import { effect, signal, type Signal } from '@preact/signals'
import { render, type ComponentChildren } from 'preact'
import { createPortal } from 'preact/compat'
import { Color } from 'three'
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'preact/hooks'
import type { Diag, Expr, Span, Stmt } from '../lang/ast'
import { findDef } from '../lang/defs'
import { extractParams, formatParam, includedParams, type Param } from '../lang/params'
import { parse } from '../lang/parser'
import type { CheckOut, EvalResult, PartOut, TreeNode } from '../kernel/run'
import { MAC, createEditor } from './editor'
import { KeysDialog, keysOpen } from './chat'
import { AgentSidebar } from './agent-sidebar'
import { agentSidebarCollapsed, openAgentSidebar, toggleAgentSidebar } from './agent-sidebar-state'
import { startCall } from './voice'
import { rank } from './fuzzy'
import {
  active, autosave, bodies, busy, clearPreview, conflict, createFile, createFolder, dirty, dirs, disk, duplicate, editor, exportProjectZip, files, flash,
  catalog, highlight, instancesAt, loadProject, partInstances, meshFor, move, open, preview, previewStl, project, projectLibs, projectTree, refreshTree, remove, result, save, scheduleEval,
  scheduleSave, setAutosave, setIncludedParam, shown, takeDisk, text, toast, view, TEXT_FILE, isModel, fileText,
  activeProject, declaredParts, manifestErrors, partsByModel, projects, scopedDirs, scopedFiles, setActiveProject,
} from './store'
import { declaredStlPath, isManifest, projectOf, type ModelGroup, type Project } from './manifest'
import { LOOKS, OVERLAYS, Viewport, type ColorMode, type Display, type Gizmo, type Look, type Measure, type Navigation, type Overlays, type Pose, type Section, type View } from './viewport'
import { openEnclosure, showBoard, showSchematic } from '../electronics/state'
import { spiceCommentTokens, spiceLanguage } from '../electronics/spice-mode'
import { PcbArea, PcbHeader } from './pcb'
import { SchematicArea, SchematicHeader } from './schematic'
import { BoardChecksArea } from './boardchecks'
import { CalculatorsArea } from './calculators'
import { MaterialsArea } from './materials'
import { BomArea } from './bom'
import { FINISHES } from '../analysis/materials'
import { CIRCUIT_TEMPLATE, CircuitArea, CircuitHeader, circuitDiags, circuitRun } from './circuit'
import { sampleWith, track } from './usage'
import { AnalyticsArea } from './insights'
import {
  Areas, areaHints, defineArea, hovered, leafExists, maximized, resetWorkspace, setWorkspace, splitArea, toggleArea, toggleMaximize,
  workspaces, activeId, active as activeSpace, type Leaf,
} from './areas'
import { THEMES, motion, setMotion, setTheme, theme, type Motion } from './themes'
import { AnalysisPanel, HeatLegend, heatmap, materialColors, materials as materialsVersion, sectionAreas } from './analysis'
import { analysisMaterial, catalogMasses, idOf, massCentre, massOf } from '../analysis/bom'
import { activateOnKey, download, loadLS, saveLS } from './util'
import './style.css'
import './themes.css'
import './workbench.css' // shell chrome: imported last so it can tighten the toolbar/statusbar
import { ProjectSidebar, openCreateProject } from './projects' // worker E
import { AssetPreview, openAssetPreview } from './asset-preview' // worker E

/** Every open 3D view, by area id. The first one renders the agent's snapshots. */
const viewports = new Map<string, Viewport>()
/** Part names hidden in the Parts panel, applied to every 3D view (and to new ones). */
const hiddenParts = signal<Set<string>>(new Set())
const palette = signal<null | 'files' | 'commands'>(null)
const helpOpen = signal(false)
/** Cursor line and column in the editor, for the status bar. */
const cursor = signal<[number, number]>([1, 1])
export const navigation = signal<Navigation>(loadLS('scad.nav', 'default') as Navigation)
const recent = signal<string[]>((() => {
  const v = loadLS('scad.recent', [] as string[])
  return Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : []
})())
effect(() => {
  const f = active.value
  if (!f) return
  const next = [f, ...recent.peek().filter(x => x !== f)].slice(0, 12)
  recent.value = next
  saveLS('scad.recent', JSON.stringify(next))
})

const lineOf = (file: string, pos: number) => ((file === active.value ? text.value : disk.get(file)) ?? '').slice(0, pos).split('\n').length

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

/** Jump to where `name` (used at `pos`) is defined, opening its file if needed, and select the name there. */
function goToDef(name: string, pos: number) {
  const from = active.value
  if (!from) return
  const all = { ...Object.fromEntries(disk), [from]: text.value }
  const def = findDef(name, from, pos, all)
  if (!def) return flash(`no definition of ${name} found`)
  const re = new RegExp(`(?<![\\w$])${name.replace(/\$/g, '\\$')}(?![\\w$])`, 'g')
  re.lastIndex = def.start
  const at = re.exec(all[def.file])?.index ?? def.start
  const select = () => editor.select({ file: def.file, start: at, end: at + name.length })
  if (def.file === from) return select()
  clearPreview()
  // false: the user kept their unsaved edits, or autosaving them failed
  void open(def.file).then(ok => { if (ok && active.value === def.file) select() })
}

/** Read-only supporting assets (worker E previews these; the editor must never open them). */
const ASSET_FILE = /\.(md|txt|png|jpe?g|gif|webp|svg|kicad_pro|3mf|pdf|csv)$/i

/** Open a project file: .scad/.cir in the editor, .stl as a preview in the viewport, KiCad boards
 *  and schematics in the PCB and Schematic areas, and read-only assets in the asset preview. */
function showFile(f: string) {
  const ext = f.toLowerCase().split('.').pop()
  track(ext === 'stl' ? 'open:stl preview' : ext === 'kicad_pcb' ? 'open:board' : ext === 'kicad_sch' ? 'open:schematic' : 'open:file')
  if (ext === 'stl') return act(() => previewStl(f))()
  if (ext === 'kicad_pcb') return showBoard(f)
  if (ext === 'kicad_sch') return showSchematic(f)
  if (isManifest(f)) return flash(manifestNote(f))
  // .md, .png, .pdf, .kicad_pro … are read-only previews, never editor buffers (an empty buffer
  // would autosave over them)
  if (ASSET_FILE.test(f)) return openAssetPreview(f)
  // .jpg, .csv, .py … don't open in the editor (an empty buffer would autosave over them)
  if (!TEXT_FILE.test(f)) return flash(`${f}: not a text file`)
  clearPreview()
  void open(f)
}

/** What a project.json or part.json row says when clicked: they are edited outside the IDE. */
function manifestNote(f: string) {
  const errs = manifestErrors.value.filter(e => e.file === f)
  if (errs.length) return `${f}: ${errs.map(e => e.message).join('; ')}`
  const proj = projects.value.find(p => `${p.dir}/project.json` === f)
  if (proj) return `${f}: project "${proj.name}", ${proj.models.length} model${proj.models.length === 1 ? '' : 's'} (edit it in a text editor; it reloads on save)`
  const parts = [...partsByModel.value].find(([m]) => m.slice(0, m.lastIndexOf('/') + 1) + 'part.json' === f)?.[1]
  return `${f}: ${parts ? `${parts.length} declared part${parts.length === 1 ? '' : 's'}` : 'manifest'} (edit it in a text editor; it reloads on save)`
}

/** Keyboard access for clickable rows: focusable, Enter or Space acts like a click. */
const pressable = (f: () => void) => ({
  role: 'treeitem' as const, tabIndex: 0,
  onKeyDown: activateOnKey(f),
})

const typing = (e: Event) => {
  const t = e.target as HTMLElement | null
  return !!t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))
}

// --- shell ------------------------------------------------------------------

function App() {
  useEffect(() => { loadProject().catch(e => flash(`load failed: ${e.message}`)) }, [])
  useEffect(() => {
    const mod = (e: KeyboardEvent) => (MAC ? e.metaKey : e.ctrlKey)
    // capture phase, so these win over the editor and the browser's own shortcuts
    const global = (e: KeyboardEvent) => {
      const k = e.key.toLowerCase()
      if (mod(e) && !e.altKey && k === 'p') { e.preventDefault(); openPalette(e.shiftKey ? 'commands' : 'files') }
      else if (mod(e) && !e.altKey && !e.shiftKey && k === 'k') { e.preventDefault(); openPalette('commands') }
      else if (e.ctrlKey && e.code === 'Space' && !typing(e)) { e.preventDefault(); toggleMaximize() }
      else if (mod(e) && e.shiftKey && !e.altKey && k === 'f') { e.preventDefault(); toggleFullscreen() }
    }
    // Blender-style: plain keys act on the area under the pointer, unless typing somewhere
    const local = (e: KeyboardEvent) => {
      if (e.defaultPrevented || typing(e) || e.repeat) return
      if (e.key === '?' ) { helpOpen.value = !helpOpen.value; e.preventDefault(); return }
      if (e.key === 'Escape') { helpOpen.value = false; pie.value = null; keysOpen.value = false; return }
      const id = hovered.value, vp = id ? viewports.get(id) : undefined
      if (id && vp && !e.metaKey && viewKey(id, vp, e)) e.preventDefault()
    }
    addEventListener('keydown', global, true)
    addEventListener('keydown', local)
    return () => { removeEventListener('keydown', global, true); removeEventListener('keydown', local) }
  }, [])
  return (
    <div class="workspace-shell">
      <ProjectSidebar><FileList /></ProjectSidebar>
      <main class="workspace-center">
        <TopBar />
        <Areas />
        <StatusBar />
      </main>
      <AgentSidebar />
      <AssetPreview />
      {toast.value && <div class="toast" role="status">{toast.value}</div>}
      {palette.value && <Palette mode={palette.value} close={() => { palette.value = null }} />}
      {helpOpen.value && <Shortcuts close={() => { helpOpen.value = false }} />}
      {keysOpen.value && <KeysDialog />}
      {pie.value && <PieMenu />}
    </div>
  )
}

function TopBar() {
  return (
    <header class="topbar">
      <b class="brand">scad-editor</b>
      <WorkspaceSwitcher />
      <button class="reset-layout" title="reset this workspace to its recommended layout (⌘K → Workspace: reset layout)"
        onClick={() => { resetWorkspace(); track('workspace:reset') }}>Reset layout</button>
      <ManifestWarn />
      <span class="file" title={active.value ?? ''}>{active.value ?? 'no file'}{dirty.value && <span class="dot" title="unsaved">●</span>}</span>
      <span class="topbar-group">
        <button disabled={!dirty.value} onClick={() => save().catch(e => flash(e.message))} title="save (⌘S)">Save</button>
        <label class="check-label" title="save automatically a moment after you stop typing, and when switching files">
          <input type="checkbox" checked={autosave.value} onChange={e => setAutosave((e.target as HTMLInputElement).checked)} /> autosave
        </label>
        <button class="export-zip" disabled={isModel(active.value) && !result.value?.ok} title="download the project as a zip (all source files, print-pose STLs, BOM, shopping list)"
          onClick={act(async () => { track('export:zip'); const z = await exportProjectZip(); flash(`downloaded ${z}`) })}>Export Project Zip</button>
      </span>
      <span class="grow" />
      <span class="topbar-group">
        <ThemePicker />
        <button class={agentSidebarCollapsed.value ? '' : 'on'} onClick={() => toggleAgentSidebar()} title="open or close the agent panel (chat + voice)" aria-pressed={!agentSidebarCollapsed.value}>Agent</button>
        <button onClick={() => { keysOpen.value = true }} title="paste or remove API keys (Claude, OpenAI, ElevenLabs …)" aria-label="API keys">Keys</button>
        <button onClick={() => openPalette('commands')} title="command palette (⌘K)" aria-label="command palette">⌘K</button>
        <button onClick={() => { helpOpen.value = true }} title="keyboard shortcuts (?)" aria-label="keyboard shortcuts">?</button>
      </span>
    </header>
  )
}

/** Broken project.json/part.json rows: shown in the topbar so they stay visible with the sidebar. */
function ManifestWarn() {
  const errs = manifestErrors.value
  if (!errs.length) return null
  return (
    <button class="bad" title={errs.map(e => `${e.file}: ${e.message}`).join('\n')} onClick={() => flash(`${errs[0].file}: ${errs[0].message}${errs.length > 1 ? ` (+${errs.length - 1} more)` : ''}`)}>
      ⚠ {errs.length} manifest problem{errs.length === 1 ? '' : 's'}
    </button>
  )
}

/** A compact, always-accessible workspace selector: dense topbars clip a row of tabs, a select
 *  never does (every workspace stays reachable at any width). */
function WorkspaceSwitcher() {
  return (
    <label class="theme-picker" title="workspace (the area layout for the current task)">
      <span aria-hidden="true">▦</span>
      <select value={activeId.value} aria-label="workspace" onChange={e => setWorkspace((e.target as HTMLSelectElement).value)}>
        {workspaces.value.map(w => <option key={w.id} value={w.id}>{w.label}</option>)}
      </select>
    </label>
  )
}

function ThemePicker() {
  return (
    <label class="theme-picker" title="theme">
      <span aria-hidden="true">◐</span>
      <select value={theme.value.id} aria-label="theme" onChange={e => {
        const el = e.target as HTMLSelectElement
        const r = el.getBoundingClientRect()
        setTheme(el.value, { x: r.left + r.width / 2, y: r.top + r.height / 2 })
      }}>
        {[...new Set(THEMES.map(t => t.group))].map(g => (
          <optgroup key={g} label={g}>{THEMES.filter(t => t.group === g).map(t => <option key={t.id} value={t.id}>{t.label}</option>)}</optgroup>
        ))}
      </select>
    </label>
  )
}

function StatusBar() {
  if (active.value && !isModel(active.value)) return <CircuitStatus />
  const r = result.value
  const errors = r?.diags.filter(d => d.severity === 'error').length ?? 0
  const failed = r?.checks.filter(c => !c.pass).length ?? 0
  const s = r?.stats
  return (
    <footer class="statusbar">
      <span class={`status-dot ${busy.value ? 'busy' : errors ? 'bad' : 'ok'}`} aria-hidden="true" />
      <span>
        {busy.value ? 'evaluating…'
          : errors ? <span class="bad">{errors} error{errors > 1 ? 's' : ''} · showing last good model</span>
          : s ? `${(s.evalMs + s.geomMs).toFixed(0)} ms · ${s.misses}/${s.nodes} nodes rebuilt · ${s.tris.toLocaleString()} triangles` : 'ready'}
        {failed > 0 && <span class="bad"> · {failed} check{failed > 1 ? 's' : ''} failing</span>}
      </span>
      <span class="grow" />
      {active.value && <span class="dim">Ln {cursor.value[0]}, Col {cursor.value[1]}</span>}
      <span class="dim hint">{hovered.value && viewports.has(hovered.value) ? 'MMB/LMB orbit · 1 3 7 views · 5 ortho · . frame · Ctrl Space maximize' : '⌘P files · ⌘K commands · ? shortcuts'}</span>
    </footer>
  )
}

/** The status bar while a netlist is open. */
function CircuitStatus() {
  const run = circuitRun.value?.path === active.value ? circuitRun.value : null
  const errors = circuitDiags.value.filter(d => d.severity === 'error').length
  return (
    <footer class="statusbar">
      <span class={`status-dot ${run?.running ? 'busy' : errors || run?.error ? 'bad' : 'ok'}`} aria-hidden="true" />
      <span>
        {run?.running ? 'simulating…'
          : errors ? <span class="bad">{errors} error{errors > 1 ? 's' : ''} in the netlist</span>
          : run?.error ? <span class="bad">{run.error}</span>
          : run?.output ? `${run.output.ms.toFixed(0)} ms · ${run.output.results.length} analys${run.output.results.length === 1 ? 'is' : 'es'}` : 'ready'}
      </span>
      <span class="grow" />
      <span class="dim">Ln {cursor.value[0]}, Col {cursor.value[1]}</span>
      <span class="dim hint">⌘P files · ⌘K commands · ? shortcuts</span>
    </footer>
  )
}

// --- command palette -------------------------------------------------------------

type Command = { label: string; hint?: string; run: () => void }

/** The area and focus the palette was opened from: its commands act there, and focus goes back. */
let paletteFrom: { area: string | null; focus: Element | null } = { area: null, focus: null }
function openPalette(mode: 'files' | 'commands') {
  paletteFrom = { area: hovered.value, focus: document.activeElement }
  palette.value = mode
}

function commands(): Command[] {
  const target = paletteFrom.area
  const vp = () => (target && viewports.get(target)) || viewports.values().next().value
  return [
    ...THEMES.map(t => ({ label: `Theme: ${t.label}`, run: () => setTheme(t.id) })),
    ...(['auto', 'full', 'reduced', 'off'] as Motion[]).map(m => ({ label: `Animations: ${m}`, hint: motion.value === m ? 'current' : '', run: () => setMotion(m) })),
    ...workspaces.value.map(w => ({ label: `Workspace: ${w.label}`, run: () => setWorkspace(w.id) })),
    { label: 'Workspace: reset layout', hint: activeSpace().label, run: () => resetWorkspace() },
    { label: 'Project: new project…', run: () => openCreateProject() },
    { label: 'Area: split vertically', hint: 'area under the pointer', run: () => target && splitArea(target, 'row') },
    { label: 'Area: split horizontally', hint: 'area under the pointer', run: () => target && splitArea(target, 'col') },
    { label: 'Area: maximize / restore', hint: 'Ctrl Space', run: () => toggleMaximize(target ?? maximized.value) },
    { label: '3D view: fullscreen (Esc to exit)', hint: '⌘⇧F', run: () => toggleFullscreen() },
    { label: 'Toggle agent panel (chat + voice)', run: () => toggleAgentSidebar() },
    { label: 'Toggle PCB area', run: () => toggleArea('pcb', 0.55) },
    { label: 'Toggle schematic area', run: () => toggleArea('schematic', 0.55) },
    { label: 'Toggle board checks & BOM', run: () => toggleArea('boardchecks', 0.68) },
    { label: 'Toggle circuit simulator', run: () => toggleArea('circuit', 0.6) },
    { label: 'Toggle calculators', run: () => toggleArea('calculators', 0.72) },
    { label: 'New circuit (.cir)', run: () => newFile(active.value ? parentOf(active.value) : '', 'circuit.cir') },
    { label: 'Agent: start a voice call', run: () => { openAgentSidebar(); startCall() } },
    { label: 'Toggle analysis area', run: () => toggleArea('analysis', 0.7) },
    { label: 'File: save', hint: '⌘S', run: () => { save().catch(e => flash(e.message)) } },
    { label: 'File: export project zip', run: act(async () => flash(`downloaded ${await exportProjectZip()}`)) },
    { label: 'File: new file…', run: () => newFile('') },
    { label: 'File: new folder…', run: () => newFolder('') },
    { label: `File: ${autosave.value ? 'turn off' : 'turn on'} autosave`, run: () => setAutosave(!autosave.value) },
    { label: 'View: screenshot (PNG)', run: () => screenshot(vp()) },
    { label: 'View: frame all', hint: 'Home', run: () => vp()?.frame(vp()!.bounds()) },
    { label: 'View: toggle perspective / orthographic', hint: '5', run: () => vp()?.toggleOrtho() },
    { label: `Navigation: ${navigation.value === 'blender' ? 'default (left-drag orbits)' : 'Blender (middle-drag orbits)'}`, run: () => setNavigation(navigation.value === 'blender' ? 'default' : 'blender') },
    { label: 'Settings: API keys', run: () => { keysOpen.value = true } },
    { label: 'Help: keyboard shortcuts', hint: '?', run: () => { helpOpen.value = true } },
  ]
}

function setNavigation(n: Navigation) {
  navigation.value = n
  saveLS('scad.nav', n)
  for (const v of viewports.values()) v.setNavigation(n)
  flash(n === 'blender' ? 'Blender navigation: middle-drag orbits, Shift+middle pans, wheel zooms' : 'Default navigation: left-drag orbits, right-drag pans')
}

/** Toggle browser fullscreen on the 3D view under the pointer (its whole area incl. overlays). */
function toggleFullscreen() {
  const vp = hovered.value ? viewports.get(hovered.value) : undefined
  const el = vp?.renderer.domElement.closest('.viewport') ?? document.querySelector('.viewport')
  if (!el) return
  if (document.fullscreenElement === el) { if (document.exitFullscreen) void document.exitFullscreen() }
  else if (el.requestFullscreen) void el.requestFullscreen().catch(() => {})
}

/** Save what a viewport shows as a PNG. */
function screenshot(vp: Viewport | undefined) {
  if (!vp) return flash('no 3D view is open')
  // themes with a see-through view (Blender, Aquatic, Glass) would give a transparent PNG: fill it
  const bg = vp.scene.background
  vp.scene.background ??= new Color(theme.value.vars['--bg'])
  vp.renderer.render(vp.scene, vp.camera) // the drawing buffer is only readable right after a render
  const url = vp.renderer.domElement.toDataURL('image/png')
  vp.scene.background = bg
  vp.requestRender()
  const png = Uint8Array.from(atob(url.split(',')[1]), c => c.charCodeAt(0))
  download(`${(active.value ?? 'model').split('/').pop()!.replace(/\.scad$/, '')}.png`, new Blob([png], { type: 'image/png' }))
}

function Palette({ mode, close }: { mode: 'files' | 'commands'; close: () => void }) {
  const [q, setQ] = useState('')
  const [sel, setSel] = useState(0)
  const input = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => input.current?.focus(), [mode]) // autofocus is ignored for inputs added after page load; focus before the next keystroke
  useEffect(() => { (list.current?.children[sel] as HTMLElement | undefined)?.scrollIntoView({ block: 'nearest' }) }, [sel])
  const items: Command[] = useMemo(() => {
    if (mode === 'commands') {
      const all = commands()
      const byLabel = new Map(all.map(c => [c.label, c]))
      return rank(q, all.map(c => c.label)).map(l => byLabel.get(l)!)
    }
    // recent files first when nothing is typed
    const all = scopedFiles.value
    const pool = q ? all : [...recent.value.filter(f => all.includes(f)), ...all.filter(f => !recent.value.includes(f))]
    return (q ? rank(q, pool) : pool).map(f => ({ label: f, hint: recent.value.includes(f) && !q ? 'recent' : '', run: () => showFile(f) }))
  }, [q, mode, scopedFiles.value, recent.value])
  const hits = items.slice(0, 60)
  // back to where the palette was opened (a 3D view keeps its keys); the editor otherwise
  const done = () => { close(); const f = paletteFrom.focus as HTMLElement | null; if (f?.isConnected && f !== document.body) f.focus({ preventScroll: true }); else editor.focus() }
  const choose = (c: Command | undefined) => { done(); if (c) { c.run(); track(mode === 'files' ? 'open:quick' : `command:${c.label}`) } }
  const key = (e: KeyboardEvent) => {
    if (e.key === 'Escape') done()
    else if (e.key === 'Enter') { e.preventDefault(); choose(hits[sel]) }
    else if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      e.preventDefault()
      setSel(i => Math.max(0, Math.min(hits.length - 1, i + (e.key === 'ArrowDown' ? 1 : -1))))
    }
  }
  return (
    <div class="modal-bg" onClick={done}>
      <div class="quick" role="dialog" aria-label={mode === 'files' ? 'open file' : 'commands'} onKeyDown={key} onClick={e => { e.stopPropagation(); input.current?.focus() }}>
        <input ref={input} placeholder={mode === 'files' ? 'open file…' : 'run a command…'} value={q} aria-label="search"
          onInput={e => { setQ((e.target as HTMLInputElement).value); setSel(0) }} />
        <div class="quick-list" ref={list} role="listbox">
          {hits.map((c, i) => (
            <div key={c.label} role="option" aria-selected={i === sel} class={`quick-row ${i === sel ? 'sel' : ''} ${c.label.toLowerCase().endsWith('.stl') ? 'dim' : ''}`}
              onMouseMove={() => setSel(i)} onClick={() => choose(c)}>
              <span>{c.label}</span>{c.hint && <span class="dim quick-hint">{c.hint}</span>}
            </div>
          ))}
          {!hits.length && <div class="dim quick-row">{mode === 'files' ? 'no matching files' : 'no matching commands'}</div>}
        </div>
      </div>
    </div>
  )
}

const SHORTCUTS: [string, string][] = [
  ['⌘P', 'open a file (recent first)'], ['⌘K or ⇧⌘P', 'command palette'], ['⌘S', 'save'], ['⌘/', 'comment / uncomment lines'],
  ['⌘-click or F12', 'go to definition'], ['?', 'this help'], ['Ctrl Space', 'maximize / restore the area under the pointer'], ['⌘⇧F', 'fullscreen the 3D view'],
  ['1 · 3 · 7', '3D view: front · right · top (with Ctrl: back · left · bottom)'], ['0', '3D view: isometric'], ['5', '3D view: perspective / orthographic'],
  ['2 4 6 8', '3D view: orbit in 15° steps'], ['. or Home', '3D view: frame selection / everything'],
  ['click geometry', 'select the instance and jump to its code'], ['drag a divider', 'resize areas (double-click evens them)'],
  ['drag a file onto a folder', 'move it there'],
  ['T · N', '3D view: toolbar · sidebar (item details, view settings, overlays)'], ['` (backtick)', '3D view: view pie menu'], ['Z', '3D view: shading pie menu'],
  ['Shift Z · Alt Z', '3D view: wireframe · x-ray'], ['/', '3D view: local view (only the selected part)'], ['H · Alt H', 'hide the selected part · show everything'],
  ['M', '3D view: measure tool'], ['Shift C', '3D view: frame everything'],
  ['F · B', 'PCB: fit · view from the bottom (F fits the Schematic too)'], ['wheel · drag', 'PCB, Schematic, plots: zoom · pan (double-click fits)'],
  ['click a pad, wire or part', 'PCB / Schematic: select its net or part everywhere, 3D included'], ['Esc', 'PCB / Schematic: clear the selection'],
]

function Shortcuts({ close }: { close: () => void }) {
  // take the keyboard, so Escape closes it even when opened from the palette
  const ref = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => ref.current?.focus(), [])
  return (
    <div class="modal-bg" onClick={close}>
      <div class="quick help" role="dialog" aria-label="keyboard shortcuts" tabIndex={-1} ref={ref} onClick={e => e.stopPropagation()}
        onKeyDown={e => { if (e.key === 'Escape' || e.key === '?') { e.preventDefault(); close() } }}>
        <h3>Keyboard shortcuts</h3>
        <table>{SHORTCUTS.map(([k, d]) => <tr key={k}><td><kbd>{k}</kbd></td><td>{d}</td></tr>)}</table>
        <p class="dim">Plain keys act on the area under the pointer, like Blender. Digits work as numpad keys.</p>
        <button onClick={close}>Close</button>
      </div>
    </div>
  )
}

/** Run a file operation, reporting failures as a toast. */
const act = (f: () => Promise<unknown>, done?: string) => () => { f().then(() => { if (done) flash(done) }).catch(e => flash((e as Error).message)) }
const parentOf = (p: string) => (p.includes('/') ? p.slice(0, p.lastIndexOf('/')) : '')
const baseName = (p: string) => p.slice(p.lastIndexOf('/') + 1)
const join = (dir: string, name: string) => (dir ? `${dir}/${name}` : name)

/** The manifest a new project gets; parseProject works its model folders out from the files. */
const projectJson = (name: string) => `${JSON.stringify({ name }, null, 2)}\n`

/** The active file's top-level folder, when it has no project.json yet (project.json only works there). */
function makeProjectDir(): string | null {
  const file = active.value
  const dir = file ? parentOf(file) : ''
  if (!dir || dir.includes('/')) return null
  return files.value.includes(join(dir, 'project.json')) ? null : dir
}

/** Turn the active file's folder into a project, leaving the open file open. */
async function makeFolderProject(dir: string) {
  const was = active.value
  await createFile(join(dir, 'project.json'), projectJson(baseName(dir)))
  await refreshTree()
  if (was) await open(was)
  await setActiveProject(dir)
}

function newFile(dir: string, suggest = 'untitled.scad') {
  let name = prompt(`New file in ${dir || 'the project root'} (.scad model, or .cir circuit):`, suggest)?.trim()
  if (!name) return
  if (!TEXT_FILE.test(name)) name += suggest.slice(suggest.lastIndexOf('.')) // keep the kind the caller asked for: 'New circuit' must not yield a .scad
  act(() => createFile(join(dir, name!), isModel(name) ? undefined : CIRCUIT_TEMPLATE))()
}
function newFolder(dir: string) {
  const name = prompt(`New folder in ${dir || 'the project root'}:`, 'parts')?.trim()
  if (name) act(() => createFolder(join(dir, name)))()
}
function dup(p: string) {
  const ext = p.slice(p.lastIndexOf('.'))
  let to = prompt(`Duplicate ${p} as (path from the project root):`, p.slice(0, -ext.length) + '_copy' + ext)?.trim()
  if (!to) return
  if (!TEXT_FILE.test(to)) to += ext
  act(() => duplicate(p, to!), `created ${to}`)()
}
function rename(p: string) {
  const to = prompt(`Rename or move ${p} to (path from the project root):`, p)?.trim()
  if (to && to !== p) act(() => move(p, to), `moved to ${to}`)()
}
function del(p: string, isDir: boolean) {
  const what = isDir ? `the empty folder ${p}` : p
  if (confirm(`Delete ${what}? This can't be undone from here (but committed files are in git).`)) act(() => remove(p), `deleted ${p}`)()
}

/** Drag a file or folder onto a folder (or the Files heading, for the root) to move it there. */
function dropTarget(dir: string) {
  return {
    onDragOver: (e: DragEvent) => { if (e.dataTransfer?.types.includes('text/x-scad-path')) { e.preventDefault(); (e.currentTarget as HTMLElement).classList.add('drop') } },
    onDragLeave: (e: DragEvent) => (e.currentTarget as HTMLElement).classList.remove('drop'),
    onDrop: (e: DragEvent) => {
      (e.currentTarget as HTMLElement).classList.remove('drop')
      const from = e.dataTransfer?.getData('text/x-scad-path')
      if (!from) return
      e.preventDefault()
      const to = join(dir, from.split('/').pop()!)
      if (to !== from && !(dir + '/').startsWith(from + '/')) act(() => move(from, to), `moved to ${to}`)()
    },
  }
}
const draggable = (path: string) => ({
  draggable: true,
  onDragStart: (e: DragEvent) => { e.dataTransfer?.setData('text/x-scad-path', path); e.dataTransfer!.effectAllowed = 'move' },
})

function FileList() {
  const p = project.value
  const make = makeProjectDir()
  return (
    <div class="files">
      <h3 {...dropTarget('')}>
        Files
        <span class="tree-actions">
          <button title="new .scad file" onClick={() => newFile('')}>+ file</button>
          <button title="new folder" onClick={() => newFolder('')}>+ folder</button>
          <button title="quick open (⌘P)" onClick={() => { palette.value = 'files' }}>⌘P</button>
        </span>
      </h3>
      {make && (
        <div class="makeproj">
          <button title={`write ${join(make, 'project.json')}, making the folder a project`} onClick={act(() => makeFolderProject(make))}>Make this a project</button>
        </div>
      )}
      {p ? <ProjectFiles project={p} /> : <FlatFiles />}
    </div>
  )
}

/** Project-first tree: a header, then one collapsible node per model folder, libraries, other files. */
function ProjectFiles({ project: p }: { project: Project }) {
  const tree = projectTree.value
  const libs = projectLibs.value
  const scoped = scopedFiles.value
  const name = p.name || p.dir
  // what the tree already lists: any other scoped file (project root, a model's subfolder …) needs a row too
  const listed = new Set([...tree.flatMap(g => g.groups.flatMap(f => f.files)), ...libs.flatMap(l => l.files)])
  const rest = scoped.filter(f => !listed.has(f))
  // clicking a file of another project switches to that project, so only offer files no project owns
  // (and that the tree above doesn't already list: a project.json electronics override can sit outside it)
  const other = files.value.filter(f => !projectOf(f, projects.value) && !listed.has(f))
  return (
    <>
      <div class="project-head tree-row" title={p.dir} {...dropTarget(p.dir)}>
        <span class="grow">{name}</span>
        {name !== p.dir && <span class="dim">{p.dir}</span>}
      </div>
      {tree.map(g => <ProjectModel key={g.dir} group={g} />)}
      {!tree.length && <div class="dim files-empty">no model folders with files yet</div>}
      <ProjectSection label="Libraries" hint="shared library folders of this project" count={libs.length}>
        {libs.map(l => (
          <div key={l.dir}>
            <div class="group-head dir" title={l.dir} {...dropTarget(l.dir)}>{l.label}</div>
            {l.files.map(f => <FileNode key={f} file={f} depth={2} />)}
          </div>
        ))}
      </ProjectSection>
      <ProjectSection label="Not in a model folder" hint="project files outside its model and library folders" count={rest.length}>
        {rest.map(f => <FileNode key={f} file={f} depth={1} label={f} />)}
      </ProjectSection>
      <ProjectSection label="Not in a project" hint="files that belong to no project (shared libraries, scratch files)" count={other.length}>
        {other.map(f => <FileNode key={f} file={f} depth={1} label={f} />)}
      </ProjectSection>
    </>
  )
}

/** A collapsible section of the project tree, collapsed by default. */
function ProjectSection({ label, hint, count, children }: { label: string; hint: string; count: number; children: ComponentChildren }) {
  if (!count) return null
  return (
    <details class="files-section">
      <summary class="dir tree-row" title={hint}>
        <span class="grow">{label}</span>
        <span class="dim">{count}</span>
      </summary>
      {children}
    </details>
  )
}

/** One model folder: its label, then its model files and group rows (Electronics, Docs, Media, Other). */
function ProjectModel({ group }: { group: ModelGroup }) {
  const count = group.groups.reduce((n, g) => n + g.files.length, 0)
  return (
    <details class="project-node" open>
      <summary class="tree-row dir" title={group.dir} {...dropTarget(group.dir)}>
        <span class="disclose" aria-hidden="true">▸</span>
        <span class="grow">{group.label}/</span>
        <span class="dim">{count}</span>
      </summary>
      {group.groups.map(g => (
        <div key={g.key}>
          {g.key !== 'model' && <div class="group-head dir" title={g.label} {...dropTarget(group.dir)}>{g.label}</div>}
          {g.files.map(f => <FileNode key={f} file={f} depth={1} />)}
        </div>
      ))}
    </details>
  )
}

/** A file row: click (or Enter/Space) opens it; the open one is highlighted, and it can be dragged
 *  onto a folder head to move it. */
function FileNode({ file, depth, label = baseName(file) }: { file: string; depth: number; label?: string }) {
  const on = file === (preview.value?.path ?? active.value)
  const lower = file.toLowerCase()
  const stl = lower.endsWith('.stl')
  const board = lower.endsWith('.kicad_pcb')
  const kicad = board || lower.endsWith('.kicad_sch')
  const manifest = isManifest(file)
  // read-only supporting assets (md/png/svg/…): open in the asset preview, but the server refuses
  // to move/delete them, so those actions (and dragging) are hidden — model and KiCad files keep them
  const asset = ASSET_FILE.test(file)
  return (
    <div class={`file-row tree-row ${on ? 'on' : ''} ${stl ? 'stl' : ''} ${kicad || manifest ? 'kicad' : ''}`}
      style={{ paddingLeft: 18 + depth * 12 }}
      onClick={() => showFile(file)} title={stl ? `${file} (click to preview)` : kicad ? `${file} (KiCad, read-only: click to view)` : manifest ? `${file} (manifest: edit it in a text editor)` : file}
      {...(asset ? {} : draggable(file))} {...pressable(() => showFile(file))}>
      <span class="grow">{label}</span>
      <span class="row-actions" onClick={e => e.stopPropagation()}>
        {board && <button title="open or make an enclosure model for this board" onClick={act(() => openEnclosure(file))}>⧈</button>}
        {TEXT_FILE.test(file) && <button title="duplicate" onClick={() => dup(file)}>⧉</button>}
        {!asset && <>
          <button title="rename / move" onClick={() => rename(file)}>✎</button>
          <button title="delete" onClick={() => del(file, false)}>✕</button>
        </>}
      </span>
    </div>
  )
}

/** The whole tree as a flat, folder-by-folder list: the fallback when no project is active. */
function FlatFiles() {
  const all = scopedFiles.value
  const folders = ['', ...scopedDirs.value]
  const depth = (p: string) => (p ? p.split('/').length : 0)
  return (
    <>
      {folders.map(dir => {
        const inside = all.filter(f => parentOf(f) === dir)
        return (
          <div key={dir || '.'}>
            {dir && (
              <div class="dir tree-row" style={{ paddingLeft: 10 + (depth(dir) - 1) * 12 }} {...dropTarget(dir)} {...draggable(dir)} tabIndex={0} role="treeitem" aria-label={`folder ${dir}`}>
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
              const board = /\.kicad_pcb$/i.test(f), kicad = board || /\.kicad_sch$/i.test(f), manifest = isManifest(f)
              const asset = ASSET_FILE.test(f) // read-only supporting asset: preview only, no mutate actions/drag
              return (
                <div key={f} class={`file-row tree-row ${f === (preview.value?.path ?? active.value) ? 'on' : ''} ${stl ? 'stl' : ''} ${kicad || manifest ? 'kicad' : ''}`}
                  style={{ paddingLeft: 18 + Math.max(0, depth(dir)) * 12 }}
                  onClick={() => showFile(f)} title={stl ? `${f} (click to preview)` : kicad ? `${f} (KiCad, read-only: click to view)` : manifest ? `${f} (manifest: edit it in a text editor)` : f} {...(asset ? {} : draggable(f))} {...pressable(() => showFile(f))}>
                  <span class="grow">{f.split('/').pop()}</span>
                  <span class="row-actions" onClick={e => e.stopPropagation()}>
                    {board && <button title="open or make an enclosure model for this board" onClick={act(() => openEnclosure(f))}>⧈</button>}
                    {TEXT_FILE.test(f) && <button title="duplicate" onClick={() => dup(f)}>⧉</button>}
                    {!asset && <>
                      <button title="rename / move" onClick={() => rename(f)}>✎</button>
                      <button title="delete" onClick={() => del(f, false)}>✕</button>
                    </>}
                  </span>
                </div>
              )
            })}
          </div>
        )
      })}
    </>
  )
}

// --- editor -----------------------------------------------------------------

/** One editor for the whole session: Code areas borrow its DOM, so undo, caret and scroll survive
 *  areas moving, maximizing and workspace switches. */
let sharedEditor: ReturnType<typeof createEditor> | null = null
function theEditor() {
  if (sharedEditor) return sharedEditor
  const e = createEditor(document.createElement('div'), {
    onChange: (doc, external) => {
      text.value = doc
      dirty.value = !external && doc !== disk.get(active.value ?? '')
      scheduleEval()
      if (dirty.value) scheduleSave()
    },
    onCursor: pos => {
      const ids = instancesAt(shown.value?.result.tree, active.value ?? '', pos), cur = highlight.value
      // same selection: don't make every 3D view re-mesh it on each cursor move
      if (ids.length !== cur.length || ids.some((x, i) => x !== cur[i])) highlight.value = ids
      const before = text.value.slice(0, pos)
      cursor.value = [before.split('\n').length, pos - before.lastIndexOf('\n')]
    },
    onSave: () => { save().catch(err => flash(err.message)) },
    onGoto: goToDef,
    language: () => (active.value && !isModel(active.value) ? [spiceLanguage, spiceLanguage.data.of({ commentTokens: spiceCommentTokens })] : null),
  })
  editor.focus = e.focus
  editor.setDoc = e.setDoc
  editor.select = e.select
  editor.replace = e.replace
  e.setDoc(text.value)
  e.setDark(theme.value.dark)
  effect(() => e.setDark(theme.value.dark)) // CodeMirror's own panels (search, tooltips) follow the theme
  return (sharedEditor = e)
}

function EditorPane() {
  const host = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const e = theEditor()
    host.current!.appendChild(e.view.dom)
    e.view.requestMeasure()
    return () => { e.view.dom.remove() }
  }, [])
  const r = result.value
  const ed = { current: sharedEditor }
  useEffect(() => {
    if (!r || !ed.current || !active.value) return
    const checks: Diag[] = r.checks.filter(c => !c.pass).map(c => ({ severity: 'warning', message: `check failed: ${c.label}${c.detail ? ` (${c.detail})` : ''}`, span: c.site }))
    ed.current.diagnostics([...r.diags, ...checks], active.value)
  }, [r])
  // a netlist: the simulator's parse errors and warnings
  const cd = circuitDiags.value
  useEffect(() => {
    if (ed.current && active.value && !isModel(active.value)) ed.current.diagnostics(cd, active.value)
  }, [cd])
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

type ViewState = {
  display: Display; section: Section | null; measuring: boolean
  toolbar: boolean; sidebar: boolean; overlays: Overlays; color: ColorMode; fov: number; isolated: string[] | null
  /** how the model is drawn; 'theme' follows the theme's own look */
  look: Look | 'theme'
  /** assembled, print layout or exploded (by `explode`) */
  pose: Pose; explode: number
}
const viewStates = new Map<string, Signal<ViewState>>()
const VIEW_DEFAULTS: ViewState = { display: 'solid', section: null, measuring: false, toolbar: true, sidebar: false, overlays: OVERLAYS, color: 'part', fov: 40, isolated: null, look: 'theme', pose: 'assembled', explode: 0.6 }
function viewState(id: string) {
  let s = viewStates.get(id)
  if (!s) {
    // panel and overlay choices carry over to new 3D views; cuts, tools and local view don't
    const saved = loadLS('scad.view', {} as Partial<ViewState>)
    // a preset's look (Shading starts in PBR) is that area's own: it doesn't carry over to new 3D views
    const hint = areaHints.get(id), pinned = hint && Object.hasOwn(LOOKS, hint) ? { look: hint as Look } : null
    s = signal<ViewState>({ ...VIEW_DEFAULTS, ...saved, overlays: { ...OVERLAYS, ...saved.overlays }, section: null, measuring: false, isolated: null, ...pinned })
    if (!pinned) effect(() => {
      const { toolbar, sidebar, overlays, color, fov, display, look } = s!.value
      saveLS('scad.view', JSON.stringify({ toolbar, sidebar, overlays, color, fov, display, look }))
    })
    viewStates.set(id, s)
  }
  return s
}
const patchView = (id: string, patch: Partial<ViewState>) => { const s = viewState(id); s.value = { ...s.value, ...patch } }
const primary = () => viewports.values().next().value as Viewport | undefined

// the agent's render tool: use an open 3D view, or a hidden one when no area shows the model
let headless: Viewport | null = null
view.snapshot = views => {
  let vp = primary()
  if (vp && headless) { headless.renderer.domElement.parentElement?.remove(); headless.destroy(); headless = null }
  if (!vp) {
    if (!headless) {
      const el = Object.assign(document.createElement('div'), { style: 'position:fixed;left:-9999px;width:64px;height:64px' })
      document.body.appendChild(el)
      try { headless = new Viewport(el, () => {}) } catch { el.remove(); return null } // no WebGL: no image
      headless.setColors(theme.value.scene, theme.value.dark)
    }
    vp = headless
  }
  vp.setResult(shown.value?.result ?? null) // the area's effect may not have run yet (hidden tab, timers)
  return vp.snapshot(views)
}

// views kept for other workspaces go when their area is gone (closed, retyped, workspace reset)
effect(() => {
  void workspaces.value
  for (const [id, v] of viewports) if (!v.renderer.domElement.isConnected && !leafExists(id, 'viewport')) { viewports.delete(id); v.destroy() }
})

// another file: hidden part names belong to the old one
effect(() => {
  void active.value
  if (!hiddenParts.peek().size) return
  hiddenParts.value = new Set()
  for (const v of viewports.values()) v.showAll()
})

// analysis colour maps show on every 3D view
effect(() => {
  const h = heatmap.value
  for (const v of viewports.values()) v.setHeat(h?.colors ?? null)
})

// keep every 3D view in step with the theme
effect(() => {
  const t = theme.value
  for (const v of [...viewports.values(), ...(headless ? [headless] : [])]) v.setColors(t.scene, t.dark)
})

/** Names of the parts an instance contributes to: any of its descendants' triangles in the part. */
function partsOfNode(n: TreeNode): string[] {
  const ids = idsUnder([n])
  return (shown.value?.result.parts ?? []).filter(p => p.tri.some(t => ids.has(t))).map(p => p.name)
}

/** Ids of these instances and everything under them. */
function idsUnder(ns: TreeNode[], ids = new Set<number>()) {
  for (const x of ns) { ids.add(x.id); idsUnder(x.children, ids) }
  return ids
}

/** Part names of the current selection (for hide, local view). */
function selectedParts(_vp?: Viewport) {
  const tree = shown.value?.result.tree
  return [...new Set(highlight.value.flatMap(i => { const n = findNodeById(tree, i); return n ? partsOfNode(n) : [] }))]
}

/** Blender-style view keys for the 3D view under the pointer; false if not ours. */
function viewKey(id: string, vp: Viewport, e: KeyboardEvent): boolean {
  const st = viewState(id).value
  const k = e.key.toLowerCase()
  const done = (name: string, f: () => void) => { f(); track(`key:${name}`); return true }
  // physical keys for Alt: on a Mac Option changes e.key (Option+H is "˙")
  if (e.altKey && e.code === 'KeyH') return done('unhide', () => { hiddenParts.value = new Set(); for (const v of viewports.values()) v.showAll() })
  if (e.altKey && e.code === 'KeyZ') return done('xray', () => patchView(id, { display: st.display === 'xray' ? 'solid' : 'xray' }))
  // Ctrl + 1 3 7: back, left, bottom
  if (e.ctrlKey && !e.altKey && !e.metaKey && /^(Numpad|Digit)[137]$/.test(e.code)) return done(`view-ctrl${e.code.slice(-1)}`, () => vp.key(e))
  if (e.altKey || e.metaKey || e.ctrlKey) return false
  if (k === 'n') return done('sidebar', () => patchView(id, { sidebar: !st.sidebar }))
  if (k === 't') return done('toolbar', () => patchView(id, { toolbar: !st.toolbar }))
  if (k === 'm') return done('measure', () => patchView(id, { measuring: !st.measuring }))
  if (e.shiftKey && k === 'z') return done('wireframe', () => patchView(id, { display: st.display === 'wire' ? 'solid' : 'wire' }))
  if (e.shiftKey && k === 'c') return done('frame-all', () => vp.frame(vp.bounds()))
  if (k === 'h') return done('hide', () => {
    const names = selectedParts(vp)
    if (!names.length) return flash('select something to hide (H), Alt+H shows everything')
    hiddenParts.value = new Set([...hiddenParts.value, ...names])
    for (const v of viewports.values()) for (const n of names) v.setHidden(n, true)
    highlight.value = []
  })
  if (k === '/') return done('local-view', () => {
    if (st.isolated) return patchView(id, { isolated: null })
    const names = selectedParts(vp)
    if (!names.length) return flash('select something first: / shows only its part')
    patchView(id, { isolated: names })
  })
  if (k === '`' || k === 'z') return done(k === 'z' ? 'pie-shading' : 'pie-view', () => {
    // at the pointer, or the view's centre when the pointer isn't over it
    const r = vp.renderer.domElement.getBoundingClientRect()
    const inside = pointer.x >= r.left && pointer.x <= r.right && pointer.y >= r.top && pointer.y <= r.bottom
    pie.value = { area: id, kind: k === 'z' ? 'shading' : 'view', at: inside ? pointer : { x: r.left + r.width / 2, y: r.top + r.height / 2 } }
  })
  if (vp.key(e)) { track(`key:view-${e.code.replace(/^(Numpad|Digit)/, '')}`); return true }
  return false
}

let pointer = { x: 0, y: 0 }
addEventListener('pointermove', (e: PointerEvent) => { pointer = { x: e.clientX, y: e.clientY } }, { passive: true })

/** An open pie menu: which area, which menu, where it opened. */
const pie = signal<{ area: string; kind: 'view' | 'shading'; at: { x: number; y: number } } | null>(null)

function PieMenu() {
  const p = pie.value
  const [hot, setHot] = useState(-1)
  if (!p) return null
  const vp = viewports.get(p.area)
  // Blender order: left, right, bottom, top, then the diagonals
  const items: [string, () => void][] = p.kind === 'view'
    ? [['Left', () => vp?.view('left')], ['Right', () => vp?.view('right')], ['Bottom', () => vp?.view('bottom')], ['Top', () => vp?.view('top')],
       ['Back', () => vp?.view('back')], ['Front', () => vp?.view('front')], ['Frame all', () => vp?.frame(vp.bounds())], ['Isometric', () => vp?.view('iso')]]
    : [['Wireframe', () => patchView(p.area, { display: 'wire' })], ['Solid', () => patchView(p.area, { display: 'solid' })],
       ['X-ray', () => patchView(p.area, { display: 'xray' })], ['Clay', () => patchView(p.area, { color: 'single' })],
       ['Part colours', () => patchView(p.area, { color: 'part' })], ['Materials', () => patchView(p.area, { color: 'material' })],
       ['Face orientation', () => { const o = viewState(p.area).value.overlays; patchView(p.area, { overlays: { ...o, faceOrientation: !o.faceOrientation } }) }],
       ['Random', () => patchView(p.area, { color: 'random' })]]
  const DIRS = [[-1, 0], [1, 0], [0, 1], [0, -1], [-0.71, -0.71], [0.71, -0.71], [-0.71, 0.71], [0.71, 0.71]]
  const R = 110
  const choose = (i: number) => { pie.value = null; if (i >= 0) { items[i][1](); track(`pie:${items[i][0]}`) } }
  // the nearest direction to the pointer, once it has moved away from the centre
  const aim = (e: PointerEvent) => {
    const dx = e.clientX - p.at.x, dy = e.clientY - p.at.y
    if (Math.hypot(dx, dy) < 24) return setHot(-1)
    let best = 0, bestDot = -2
    DIRS.forEach(([x, y], i) => { const d = (dx * x + dy * y) / Math.hypot(dx, dy); if (d > bestDot) { bestDot = d; best = i } })
    setHot(best)
  }
  return (
    <div class="pie-bg" onPointerMove={aim} onClick={() => choose(hot)} onContextMenu={e => { e.preventDefault(); pie.value = null }}
      onKeyUp={e => { if (e.key === 'Escape') pie.value = null }} tabIndex={-1} ref={el => el?.focus()}>
      <div class="pie" style={{ left: p.at.x, top: p.at.y }} role="menu" aria-label={`${p.kind} pie menu`}>
        <span class="pie-centre" />
        {items.map(([label], i) => (
          <button key={label} role="menuitem" class={`pie-item ${hot === i ? 'hot' : ''}`} style={{ transform: `translate(calc(${DIRS[i][0] * R}px - 50%), calc(${DIRS[i][1] * R * 0.8}px - 50%))` }}
            onPointerEnter={() => setHot(i)} onClick={e => { e.stopPropagation(); choose(i) }}>{label}</button>
        ))}
      </div>
    </div>
  )
}

function ViewPane({ id }: { id: string }) {
  const host = useRef<HTMLDivElement>(null)
  const [vp, setVp] = useState<Viewport | null>(null)
  const [measure, setMeasure] = useState<Measure | null>(null)
  const [gizmo, setGizmo] = useState<Gizmo>([])
  const [failed, setFailed] = useState<string | null>(null)
  useEffect(() => {
    // a view whose area moved or whose workspace comes back keeps its camera and scene
    let v = viewports.get(id)
    if (v) v.attach(host.current!)
    else {
      // without WebGL (blocklisted GPU, remote desktop) the rest of the app must still work
      const hint = areaHints.get(id) // a view (quad), or a look (viewState reads those)
      try { v = new Viewport(host.current!, selectInstance, hint && !Object.hasOwn(LOOKS, hint) ? hint as View : 'iso') }
      catch (e) { setFailed((e as Error).message); return }
      v.setColors(theme.value.scene, theme.value.dark)
      v.setNavigation(navigation.value)
      v.setHeat(heatmap.peek()?.colors ?? null)
      viewports.set(id, v)
    }
    v.onMeasure = setMeasure
    v.onGizmo = setGizmo
    setVp(v)
    const mine = v
    return () => {
      mine.detach()
      if (!leafExists(id, 'viewport')) { viewports.delete(id); mine.destroy() }
    }
  }, [id])
  const file = active.value
  // another file: refit, and drop this view's local view (its part names belong to the old file)
  useEffect(() => { vp?.refit(); if (viewState(id).peek().isolated) patchView(id, { isolated: null }) }, [file])
  const s = shown.value
  useEffect(() => { vp?.setResult(s?.result ?? null) }, [s, vp])
  const st = viewState(id).value
  useEffect(() => { vp?.setDisplay(st.display) }, [st.display, vp])
  const look = st.look === 'theme' ? theme.value.scene.look : st.look
  useEffect(() => { vp?.setLook(look) }, [look, vp])
  useEffect(() => { vp?.setSection(st.section) }, [st.section, vp])
  useEffect(() => { vp?.setMeasuring(st.measuring) }, [st.measuring, vp])
  useEffect(() => { vp?.setOverlays(st.overlays) }, [st.overlays, vp])
  useEffect(() => { vp?.setFov(st.fov) }, [st.fov, vp])
  useEffect(() => { vp?.setIsolated(st.isolated) }, [st.isolated, vp])
  useEffect(() => { vp?.setPose(st.pose, st.explode) }, [st.pose, st.explode, vp])
  // after setPose: Print layout and Exploded move the part meshes, so the highlight is cut from them as drawn
  const ids = highlight.value
  useEffect(() => {
    if (!vp) return
    if (!ids.length) { vp.setHighlight(null); return }
    if (st.pose !== 'assembled') {
      const tree = s?.result.tree
      vp.setHighlight(vp.drawnTriangles(idsUnder(ids.map(i => findNodeById(tree, i)).filter((n): n is TreeNode => !!n))))
      return
    }
    let live = true
    meshFor(ids).then(p => { if (live) vp.setHighlight(p) })
    return () => { live = false }
  }, [ids, s, vp, st.pose, st.explode])
  void materialsVersion.value
  useEffect(() => { vp?.setColorMode(st.color, st.color === 'material' ? materialColors((s?.result.parts ?? []).map(p => p.name)) : undefined) }, [st.color, vp, materialsVersion.value, st.color === 'material' ? s : null])
  const pv = preview.value
  useEffect(() => { vp?.showPreview(pv?.positions ?? null) }, [pv, vp])
  useEffect(() => { if (vp) for (const name of hiddenParts.value) vp.setHidden(name, true) }, [vp])
  // the BOM's masses (as mass() in checks): the code's materials, the catalog's mass_g
  const weight = useMemo(() => {
    if (!s) return null
    const masses = catalogMasses(catalog.value ?? new Map())
    return massCentre(s.result.parts, p => massOf(p, analysisMaterial(p), masses[idOf(p)]))
  }, [s, catalog.value])
  useEffect(() => { vp?.setCog(weight?.cog ?? null) }, [weight, vp])
  const r = s?.result
  return (
    // clicking the view takes keyboard focus from the editor, so view keys (1 3 7, `, N …) reach it
    <div class="viewport" ref={host} tabIndex={-1} onPointerDown={() => host.current?.focus({ preventScroll: true })}>
      {failed && <div class="empty">The 3D view needs WebGL, which this browser couldn't start ({failed}). Everything else still works.</div>}
      {st.toolbar && <Toolbar id={id} />}
      <NavGizmo axes={gizmo} pick={v => vp?.view(v)} />
      {st.overlays.stats !== false && r && (
        <div class="view-stats mono" aria-label="statistics">
          {st.isolated && <div class="accent">Local view: {st.isolated.join(', ')} <span class="dim">(/ to exit)</span></div>}
          <div>{r.parts.length} part{r.parts.length === 1 ? '' : 's'} · {r.stats.tris.toLocaleString()} tris{weight && weight.mass > 0 ? ` · ${weight.mass.toFixed(1)} g${weight.unweighed ? ` (+${weight.unweighed} unweighed)` : ''}` : ''}</div>
          {hiddenParts.value.size > 0 && <div class="dim">{hiddenParts.value.size} hidden (Alt H)</div>}
        </div>
      )}
      {!pv && <HeatLegend />}
      {!pv && st.section && vp && <SectionReadout vp={vp} section={st.section} />}
      {st.measuring && (
        <div class="measure-readout" role="status">
          {!measure ? 'Click a point on the model' : !measure.b ? 'Click a second point'
            : <MeasureText m={measure} />}
        </div>
      )}
      {st.sidebar && vp && <Sidebar id={id} vp={vp} />}
      {pv && (
        <div class="preview-banner">
          <span class="mono">{pv.path}</span>
          <span class="dim">{(pv.positions.length / 9).toLocaleString()} triangles · {pv.size.map(n => +n.toFixed(2)).join(' × ')} mm</span>
          <button onClick={clearPreview}>back to model</button>
        </div>
      )}
    </div>
  )
}

/** Blender's tool shelf (T): one active tool plus quick view actions. */
function Toolbar({ id }: { id: string }) {
  const st = viewState(id).value
  const vp = () => viewports.get(id)
  const tool = (label: string, icon: string, on: boolean, f: () => void, hint: string) => (
    <button class={on ? 'on' : ''} title={`${label} (${hint})`} aria-label={label} aria-pressed={on} onClick={() => { f(); track(`tool:${label}`) }}>{icon}</button>
  )
  return (
    <div class="toolbar" role="toolbar" aria-label="tools">
      {tool('Select', '⬚', !st.measuring, () => patchView(id, { measuring: false }), 'click geometry')}
      {tool('Measure', '📏', st.measuring, () => patchView(id, { measuring: !st.measuring }), 'M')}
      {tool('Section', '✂', !!st.section, () => patchView(id, { section: st.section ? null : { axis: 'z', at: 0.5, flip: false } }), 'cut plane')}
      <hr />
      {tool('Local view', '◎', !!st.isolated, () => { const v = vp(); if (!v) return; if (st.isolated) patchView(id, { isolated: null }); else { const n = selectedParts(v); n.length ? patchView(id, { isolated: n }) : flash('select something first') } }, '/')}
      {tool('Frame all', '⤢', false, () => vp()?.frame(vp()!.bounds()), 'Home')}
      {tool('Frame selected', '⊙', false, () => vp()?.frameSelected(), '.')}
    </div>
  )
}

function findNodeById(t: TreeNode | null | undefined, id: number): TreeNode | null {
  if (!t) return null
  if (t.id === id) return t
  for (const c of t.children) { const n = findNodeById(c, id); if (n) return n }
  return null
}

/** Blender's sidebar (N): the selected item and the view's settings. */
function Sidebar({ id, vp }: { id: string; vp: Viewport }) {
  const [tab, setTab] = useState<'item' | 'view'>('item')
  const st = viewState(id).value
  const r = shown.value?.result
  const node = highlight.value.length ? findNodeById(r?.tree, highlight.value[0]) : null
  const part = node ? partsOfNode(node).join(', ') || null : null
  const b = node?.bbox
  const f = (x: number) => (Math.abs(x) < 1e-9 ? '0' : x.toFixed(2))
  const setOverlay = (k: keyof Overlays, v: boolean) => patchView(id, { overlays: { ...st.overlays, [k]: v } })
  return (
    <aside class="sidebar" aria-label="view sidebar">
      <nav class="tabs vertical-tabs">
        <button class={tab === 'item' ? 'on' : ''} onClick={() => setTab('item')}>Item</button>
        <button class={tab === 'view' ? 'on' : ''} onClick={() => setTab('view')}>View</button>
      </nav>
      {tab === 'item' ? (
        !node ? <div class="dim small">Click geometry to inspect it.</div> : (
          <div class="props">
            <div class="mono">{node.mod}{node.label}</div>
            {node.site && <button class="link" onClick={() => goto(node.site)}>{node.site.file.split('/').pop()}:{lineOf(node.site.file, node.site.start)}</button>}
            {part && <div><span class="dim">part</span> {part}</div>}
            {b && <>
              <div class="dim">location (centre)</div><div class="mono">{b[0].map((x, i) => f((x + b[1][i]) / 2)).join(', ')}</div>
              <div class="dim">dimensions</div><div class="mono">{b[1].map((x, i) => f(x - b[0][i])).join(' × ')} mm</div>
              <div class="dim">min</div><div class="mono">{b[0].map(f).join(', ')}</div>
              <div class="dim">max</div><div class="mono">{b[1].map(f).join(', ')}</div>
            </>}
            <div class="dim">children</div><div>{node.children.length}</div>
          </div>
        )
      ) : (
        <div class="props">
          <label>field of view <input type="range" min={15} max={90} value={st.fov} aria-label="field of view" onInput={e => patchView(id, { fov: (e.target as HTMLInputElement).valueAsNumber })} /> {st.fov}°</label>
          <button onClick={() => vp.toggleOrtho()}>{vp.isOrtho ? 'Orthographic → perspective' : 'Perspective → orthographic'} (5)</button>
          <label>navigation <select value={navigation.value} aria-label="navigation" onChange={e => setNavigation((e.target as HTMLSelectElement).value as Navigation)}>
            <option value="default">default (left-drag orbits)</option><option value="blender">Blender (middle-drag orbits)</option>
          </select></label>
          <div class="dim">overlays</div>
          {(Object.keys(OVERLAYS) as (keyof Overlays)[]).map(k => (
            <label key={k} class="check-label"><input type="checkbox" checked={st.overlays[k]} onChange={e => setOverlay(k, (e.target as HTMLInputElement).checked)} /> {OVERLAY_LABELS[k]}</label>
          ))}
        </div>
      )}
    </aside>
  )
}

const OVERLAY_LABELS: Record<keyof Overlays, string> = { grid: 'floor grid', axes: 'axes', edges: 'edges', ghosts: '% and # ghosts', bounds: 'bounding boxes', cog: 'centre of gravity', faceOrientation: 'face orientation', stats: 'statistics' }

const AXIS_VIEW: Record<string, [View, View]> = { x: ['right', 'left'], y: ['back', 'front'], z: ['top', 'bottom'] }

/** Blender's navigation gizmo: the world axes as seen from the camera; click one to look along it. */
function NavGizmo({ axes, pick }: { axes: Gizmo; pick: (v: View) => void }) {
  if (!axes.length) return null
  const R = 30, C = 38
  // draw back to front so the nearer end overlaps
  const ends = axes.flatMap(a => [{ ...a, sign: 1 }, { axis: a.axis, x: -a.x, y: -a.y, z: -a.z, sign: -1 }]).sort((p, q) => p.z - q.z)
  return (
    <svg class="nav-gizmo" width={C * 2} height={C * 2} viewBox={`0 0 ${C * 2} ${C * 2}`} role="group" aria-label="view axes">
      {axes.map(a => <line key={a.axis} x1={C} y1={C} x2={C + a.x * R} y2={C + a.y * R} class={`gz-${a.axis}`} />)}
      {ends.map(e => (
        <g key={e.axis + e.sign} class={`gz-end gz-${e.axis} ${e.sign < 0 ? 'neg' : ''}`} transform={`translate(${C + e.x * R} ${C + e.y * R})`}
          onClick={() => pick(AXIS_VIEW[e.axis][e.sign > 0 ? 0 : 1])} role="button" aria-label={`look from ${e.sign > 0 ? '+' : '-'}${e.axis.toUpperCase()}`}>
          <circle r={e.sign > 0 ? 8 : 6} />
          {e.sign > 0 && <text dy="3.5">{e.axis.toUpperCase()}</text>}
        </g>
      ))}
    </svg>
  )
}

/** Cross-section area of each part at the section plane (useful for stress and flow estimates). */
function SectionReadout({ vp, section }: { vp: Viewport; section: Section }) {
  const s = shown.value
  const areas = useMemo(() => {
    const at = vp.sectionAt(section) // the plane as set now, not as last applied
    return at === null ? [] : sectionAreas('xyz'.indexOf(section.axis) as 0 | 1 | 2, at).map(a => ({ ...a, at }))
  }, [section, s, vp])
  if (!areas.length) return null
  return (
    <div class="section-readout" role="status">
      <span class="dim">section {section.axis} = {areas[0].at.toFixed(2)} mm</span>
      {areas.map(a => <span key={a.name}><span class="mono">{a.name}</span> {a.area.toFixed(1)} mm²</span>)}
    </div>
  )
}

function MeasureText({ m }: { m: Measure }) {
  const d = m.b!.map((x, i) => x - m.a[i])
  const f = (x: number) => x.toFixed(2)
  return <><b>{f(Math.hypot(...d))} mm</b> <span class="dim">Δx {f(d[0])} · Δy {f(d[1])} · Δz {f(d[2])}</span></>
}

/** A header dropdown whose panel floats above everything, so a scrolling header can't clip it. */
function Popover({ label, title, children }: { label: string; title: string; children: preact.ComponentChildren }) {
  const [at, setAt] = useState<{ left: number; top: number } | null>(null)
  const ref = useRef<HTMLDetailsElement>(null)
  const menu = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!at) return
    // click elsewhere closes it, like a menu
    const away = (e: PointerEvent) => {
      const t = e.target as Node
      if (!ref.current?.contains(t) && !menu.current?.contains(t)) { ref.current!.open = false; setAt(null) }
    }
    addEventListener('pointerdown', away, true)
    return () => removeEventListener('pointerdown', away, true)
  }, [at])
  return (
    <details class="popover" ref={ref} onToggle={e => {
      const d = e.currentTarget as HTMLDetailsElement
      if (!d.open) return setAt(null)
      const r = d.querySelector('summary')!.getBoundingClientRect()
      setAt({ left: Math.min(r.left, innerWidth - 230), top: r.bottom + 4 })
    }}>
      <summary title={title}>{label}</summary>
      {/* in <body>: inside the area, a filter or transform would make "fixed" relative to the area */}
      {at && createPortal(<div class="menu popover-menu" ref={menu} style={{ position: 'fixed', left: at.left, top: at.top }}>{children}</div>, document.body)}
    </details>
  )
}

function ViewHeader({ id }: { id: string }) {
  const state = viewState(id)
  const st = state.value
  const set = (patch: Partial<ViewState>) => { state.value = { ...st, ...patch } }
  const vp = () => viewports.get(id)
  const pv = !!preview.value
  const COLORS: [ColorMode, string][] = [['part', 'part colours'], ['material', 'materials (Analysis)'], ['random', 'random per part'], ['single', 'clay']]
  return (
    <>
      <select class="view-select" aria-label="view" value="" onChange={e => { const v = (e.target as HTMLSelectElement).value as View; if (v) { vp()?.view(v); track(`view:${v}`) } (e.target as HTMLSelectElement).value = '' }}>
        <option value="">View</option>
        {(['iso', 'front', 'back', 'right', 'left', 'top', 'bottom'] as View[]).map(v => <option key={v} value={v}>{v}</option>)}
      </select>
      <button title="perspective / orthographic (5)" aria-label="perspective or orthographic" onClick={() => vp()?.toggleOrtho()}>⧉</button>
      <Popover label="Overlays ▾" title="viewport overlays">
        {(Object.keys(OVERLAYS) as (keyof Overlays)[]).map(k => (
          <label key={k} class="check-label"><input type="checkbox" checked={st.overlays[k]} onChange={e => set({ overlays: { ...st.overlays, [k]: (e.target as HTMLInputElement).checked } })} /> {OVERLAY_LABELS[k]}</label>
        ))}
      </Popover>
      <span class="seg" role="group" aria-label="shading">
        {(['wire', 'solid', 'xray'] as Display[]).map(d => (
          <button key={d} class={st.display === d ? 'on' : ''} aria-pressed={st.display === d} disabled={pv} onClick={() => set({ display: d })}
            title={{ wire: 'wireframe (Shift Z)', solid: 'solid', xray: 'x-ray (Alt Z)' }[d]}>{d}</button>
        ))}
      </span>
      <span class="seg" role="group" aria-label="pose">
        {([['assembled', 'Assembled', 'parts placed by at='], ['print', 'Print', 'print layout: every part in print pose, spread over the bed (what the project zip packs)'], ['exploded', 'Exploded', 'parts pushed out from the assembly centre']] as [Pose, string, string][]).map(([p, l, t]) => (
          <button key={p} class={st.pose === p ? 'on' : ''} aria-pressed={st.pose === p} disabled={pv} title={t} onClick={() => { set({ pose: p }); track(`view:pose ${p}`) }}>{l}</button>
        ))}
      </span>
      {st.pose === 'exploded' && <input type="range" min={0} max={2} step={0.05} value={st.explode} title="explode distance" aria-label="explode distance"
        onInput={e => set({ explode: (e.target as HTMLInputElement).valueAsNumber })} />}
      <Popover label="Shading ▾" title="look and shading colour (Z for the pie)">
        <label class="check-label" title="how the model is drawn">look
          <select value={st.look} aria-label="look" onChange={e => { const v = (e.target as HTMLSelectElement).value as ViewState['look']; set({ look: v }); track(`view:look ${v}`) }}>
            <option value="theme">theme's ({LOOKS[theme.value.scene.look].label})</option>
            {(Object.keys(LOOKS) as Look[]).map(l => <option key={l} value={l}>{LOOKS[l].label}</option>)}
          </select>
        </label>
        {COLORS.map(([c, l]) => <label key={c} class="check-label"><input type="radio" name={`color-${id}`} checked={st.color === c} onChange={() => set({ color: c })} /> {l}</label>)}
        <label class="check-label"><input type="checkbox" checked={st.overlays.faceOrientation} onChange={e => set({ overlays: { ...st.overlays, faceOrientation: (e.target as HTMLInputElement).checked } })} /> face orientation</label>
      </Popover>
      <select value={st.section?.axis ?? ''} title="cut the model with a plane" aria-label="section plane"
        onChange={e => { const axis = (e.target as HTMLSelectElement).value as Section['axis'] | ''; set({ section: axis ? { axis, at: st.section?.at ?? 0.5, flip: st.section?.flip ?? false } : null }) }}>
        <option value="">no section</option>
        <option value="x">section X</option>
        <option value="y">section Y</option>
        <option value="z">section Z</option>
      </select>
      {st.section && (
        <>
          <input type="range" min={0} max={1} step={0.002} value={st.section.at} title="section position" aria-label="section position"
            onInput={e => set({ section: { ...st.section!, at: Number((e.target as HTMLInputElement).value) } })} />
          <button title="keep the other side" onClick={() => set({ section: { ...st.section!, flip: !st.section!.flip } })}>flip</button>
        </>
      )}
      <button title="save a PNG of this view" aria-label="screenshot" onClick={() => { screenshot(vp()); track('tool:screenshot') }}>📷</button>
      <span class="grow" />
      <button class={st.toolbar ? 'on' : ''} title="toolbar (T)" aria-label="toolbar" onClick={() => set({ toolbar: !st.toolbar })}>T</button>
      <button class={st.sidebar ? 'on' : ''} title="sidebar (N)" aria-label="sidebar" onClick={() => set({ sidebar: !st.sidebar })}>N</button>
    </>
  )
}


// --- outliner -------------------------------------------------------------------

/** Show or hide a part in every 3D view. */
function setPartHidden(name: string, hide: boolean) {
  const next = new Set(hiddenParts.value)
  hide ? next.add(name) : next.delete(name)
  hiddenParts.value = next
  for (const v of viewports.values()) v.setHidden(name, hide)
}

/** A row of the outliner: a part path, with its part if it has geometry of its own. */
type PartRow = { path: string; part?: PartOut; kids: PartRow[] }

function partRows(parts: PartOut[]): PartRow[] {
  const top: PartRow[] = [], rows = new Map<string, PartRow>()
  const row = (path: string): PartRow => {
    let r = rows.get(path)
    if (r) return r
    rows.set(path, (r = { path, kids: [] }))
    const up = path.lastIndexOf('/')
    ;(up < 0 ? top : row(path.slice(0, up)).kids).push(r)
    return r
  }
  for (const p of parts) row(p.name).part = p
  return top
}

/** The parts drawn for a row: its own and its sub-assembly's. */
const partsUnder = (r: PartRow): string[] => [...(r.part ? [r.part.name] : []), ...r.kids.flatMap(partsUnder)]

const KINDS = [['', 'all'], ['printed', 'printed'], ['vitamin', 'vitamins'], ['board', 'boards']] as const

/** Blender's Outliner: the part tree (paths), with hide, solo, local view and check badges per part. */
function Outliner() {
  const r = shown.value?.result
  const [q, setQ] = useState('')
  const [kind, setKind] = useState('')
  const [closed, setClosed] = useState<Set<string>>(new Set())
  const [open, setOpen] = useState<Set<string>>(new Set())
  if (!r?.parts.length) return <div class="empty">No geometry yet.</div>
  const needle = q.trim().toLowerCase()
  const all = r.parts.map(p => p.name)
  const checks = (result.value?.ok ? result.value : r).checks
  // local view in every 3D view: the Outliner isn't tied to one
  const isolated = (names: string[]) => [...viewports.keys()].some(id => viewState(id).value.isolated?.join() === names.join())
  const isolate = (names: string[]) => {
    const on = isolated(names)
    for (const id of viewports.keys()) patchView(id, { isolated: on ? null : names })
  }
  const setHidden = (names: string[], hide: boolean) => { for (const n of names) setPartHidden(n, hide) }
  // solo: hide everything else; again shows all
  const soloed = (names: string[]) => all.every(n => hiddenParts.value.has(n) !== names.includes(n))
  const solo = (names: string[]) => {
    const on = soloed(names)
    setHidden(names, false)
    setHidden(all.filter(n => !names.includes(n)), !on)
  }
  const shows = (row: PartRow): boolean =>
    (!!row.part && (!kind || row.part.kind === kind) && (!needle || row.path.toLowerCase().includes(needle))) || row.kids.some(shows)
  // a function, not a component: one defined in here would remount its subtree on every render
  const Row = (row: PartRow, depth: number): preact.JSX.Element => {
    const p = row.part, names = partsUnder(row)
    const hidden = names.every(n => hiddenParts.value.has(n)), isClosed = closed.has(row.path), isOpen = open.has(row.path)
    const mine = checks.filter(c => c.parts.includes(row.path)), bad = mine.filter(c => !c.pass)
    const leaf = row.path.slice(row.path.lastIndexOf('/') + 1)
    const color = typeof p?.color === 'string' ? p.color : p?.material ? FINISHES[p.material].color : p ? '#9aa3ad' : 'transparent'
    const toggle = (set: Set<string>, f: (s: Set<string>) => void) => { const n = new Set(set); n.has(row.path) ? n.delete(row.path) : n.add(row.path); f(n) }
    return (
      <div key={row.path}>
        <div class="row outliner-row" role="treeitem" aria-expanded={row.kids.length ? !isClosed : undefined} style={{ paddingLeft: depth * 14 + 4 }}>
          <span class="caret" onClick={() => row.kids.length ? toggle(closed, setClosed) : toggle(open, setOpen)}>{(row.kids.length ? !isClosed : isOpen) ? '▾' : '▸'}</span>
          <span class="swatch" style={{ background: color }} />
          <span class={`mono grow ${hidden ? 'dim' : ''}`} title={`${row.path}: click to highlight, double-click to frame`}
            onClick={() => { highlight.value = names.flatMap(n => partInstances(r.tree, n)) }}
            onDblClick={() => { for (const v of viewports.values()) v.frameParts(names) }}>{leaf}</span>
          {p && p.count > 1 && <span class="dim small">×{p.count}</span>}
          {mine.length > 0 && <span class={`small ${bad.length ? 'bad' : 'ok'}`} title={mine.map(c => `${c.pass ? '✓' : '✗'} ${c.label}`).join('\n')}>{bad.length ? `✗${bad.length}` : `✓${mine.length}`}</span>}
          {p && <span class="dim small">{(p.volume / 1000).toFixed(2)} cm³</span>}
          <button class="icon" title="solo: hide every other part (again: show all)" aria-label={`solo ${row.path}`} aria-pressed={soloed(names)} onClick={() => { solo(names); track('outliner:solo') }}>◉</button>
          <button class="icon" title="local view: show only this (/)" aria-label={`isolate ${row.path}`} aria-pressed={isolated(names)} onClick={() => isolate(names)}>◎</button>
          <button class={`icon ${hidden ? 'off' : ''}`} title={hidden ? 'show' : 'hide (H)'} aria-label={`show ${row.path}`} aria-pressed={!hidden}
            onClick={() => { setHidden(names, !hidden); track('outliner:visibility') }}>{hidden ? '◌' : '👁'}</button>
        </div>
        {!isClosed && row.kids.filter(shows).map(k => Row(k, depth + 1))}
        {isOpen && partInstances(r.tree, row.path).map((id, i, all) => { const n = findNodeById(r.tree, id); return n && <InstanceRow key={id} n={n} depth={depth + 1} sel={new Set(highlight.value)} open={new Set()} tag={all.length > 1 ? `[${i}]` : undefined} /> })}
      </div>
    )
  }
  return (
    <div class="outliner">
      <div class="outliner-search">
        <input placeholder="filter…" aria-label="filter parts" value={q} onInput={e => setQ((e.target as HTMLInputElement).value)} />
        <select value={kind} aria-label="part kind" onChange={e => setKind((e.target as HTMLSelectElement).value)}>
          {KINDS.map(([k, l]) => <option key={k} value={k}>{l}</option>)}
        </select>
      </div>
      <div class="tree" role="tree">{partRows(r.parts).filter(shows).map(row => Row(row, 0))}</div>
      {r.ghosts.length > 0 && <div class="dim small outliner-note">{r.ghosts.length} ghost{r.ghosts.length > 1 ? 's' : ''} (% / #): toggle them under Overlays.</div>}
    </div>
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

/** tag: the instance's index among its part's repeats ("head/M3x8 SHCS[0]"), in the Outliner */
function InstanceRow({ n, depth, sel, open, tag }: { n: TreeNode; depth: number; sel: Set<number>; open: Set<number>; tag?: string }) {
  const [expanded, setExpanded] = useState<boolean | null>(null)
  const isOpen = expanded ?? (depth < 1 || open.has(n.id))
  const site = n.site && n.site.file === active.value ? `L${lineOf(n.site.file, n.site.start)}` : n.site ? `${n.site.file.split('/').pop()}:${lineOf(n.site.file, n.site.start)}` : ''
  return (
    <div>
      <div class={`row ${sel.has(n.id) ? 'sel' : ''} ${n.mod ? 'mod' : ''}`} style={{ paddingLeft: depth * 14 + 4 }} onClick={() => selectInstance(n.id)} {...pressable(() => selectInstance(n.id))}>
        <span class="caret" onClick={e => { e.stopPropagation(); setExpanded(!isOpen) }}>{n.children.length ? (isOpen ? '▾' : '▸') : ' '}</span>
        {tag && <span class="dim mono">{tag}</span>}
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
    case 'lc_cfor': label = 'for (;;)'; sub.push(...e.init.map(x => x.value), e.cond, ...e.update.map(x => x.value), e.body); break
  }
  return { label: pre + label, span: e.span, kids: sub.map(x => exprItem(x, src)) }
}

function AstPanel() {
  const [showExpr, setShowExpr] = useState(false)
  const src = text.value
  const file = active.value ?? ''
  const r = useMemo(() => parse(src, file), [src, file])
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
      <div class="row" style={{ paddingLeft: depth * 14 + 4 }} onClick={() => editor.select(it.span)} {...pressable(() => editor.select(it.span))}>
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
  void result.value // an included file's edit (here or on disk) re-runs the model: re-read it then
  const stmts = useMemo(() => parse(src, file).stmts, [src, file])
  const params = useMemo(() => extractParams(stmts, src), [stmts, src])
  // included files' parameters (zyn_node.scad's can size lives in dims.scad), each under its file name
  const included = includedParams(stmts, file, fileText)
  if (!params.length && !included.length) return null
  const grouped = (ps: Param[]) => {
    const groups = [...new Set(ps.map(p => p.group))]
    return groups.map(g => (
      <div key={g}>
        {groups.length > 1 && <div class="dir">{g}</div>}
        {ps.filter(p => p.group === g).map(p => <ParamRow key={p.name} p={p} />)}
      </div>
    ))
  }
  return (
    <div class="params">
      <h3>Parameters</h3>
      {grouped(params)}
      {included.map(inc => (
        <div key={inc.file}>
          <h3 title={`${inc.file}: edits are saved there`}>{inc.file.split('/').pop()}</h3>
          {grouped(inc.params)}
        </div>
      ))}
    </div>
  )
}

function ParamRow({ p }: { p: Param }) {
  const set = (v: Param['value']) => p.span.file === active.value ? editor.replace(p.span, formatParam(v)) : void setIncludedParam(p.span.file, p.name, v)
  const val = p.value
  let control
  if (p.options) {
    control = (
      <select aria-label={p.name} value={String(val)} onChange={e => { const raw = (e.target as HTMLSelectElement).value; set(typeof p.options![0].value === 'number' ? Number(raw) : raw) }}>
        {p.options.map(o => <option key={String(o.value)} value={String(o.value)}>{o.label}</option>)}
      </select>
    )
  } else if (typeof val === 'boolean') {
    control = <input type="checkbox" aria-label={p.name} checked={val} onChange={e => set((e.target as HTMLInputElement).checked)} />
  } else if (typeof val === 'number') {
    const step = p.step ?? (String(val).includes('.') ? 0.1 : 1)
    // an emptied field means "still typing", not 0
    const num = (e: Event) => { const el = e.target as HTMLInputElement; if (el.value.trim() !== '' && Number.isFinite(el.valueAsNumber)) set(el.valueAsNumber) }
    control = (
      <>
        {p.min !== undefined && p.max !== undefined && <input type="range" aria-label={p.name} min={p.min} max={p.max} step={step} value={val} onInput={num} />}
        <input type="number" aria-label={p.name} step={step} value={val} onChange={num} />
      </>
    )
  } else {
    control = (
      <input type="text" aria-label={p.name} value={Array.isArray(val) ? formatParam(val) : String(val)} onChange={e => {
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

function setPartShown(name: string, show: boolean) {
  const next = new Set(hiddenParts.value)
  show ? next.delete(name) : next.add(name)
  hiddenParts.value = next
  for (const v of viewports.values()) v.setHidden(name, !show)
}

/** A model with a part.json: its declared parts (where each comes from, export target, checks), then
 *  any evaluated part it leaves out. */
function DeclaredParts({ file, r, checks }: { file: string; r: EvalResult; checks: CheckOut[] }) {
  const declared = declaredParts(file, r)!
  const hidden = hiddenParts.value
  const covered = new Set(declared.flatMap(d => (d.part ? [d.part.name] : [])))
  const rest = r.parts.filter(p => p.kind === 'printed' && !covered.has(p.name))
  return (
    <>
      <div class="dim">Declared in part.json · exports as {declaredStlPath(file, '<part>').split('/').pop()}</div>
      <table>
        <thead><tr><th /><th>part</th><th>from</th><th>size (mm)</th><th>checks</th></tr></thead>
        <tbody>
          {declared.map(d => {
            const mine = d.part ? checks.filter(c => c.parts.includes(d.part!.name)) : []
            const bad = mine.filter(c => !c.pass).length
            return (
              <tr key={d.name}>
                <td>{d.part && <input type="checkbox" aria-label={`show ${d.name}`} checked={!hidden.has(d.part.name)} onChange={e => setPartShown(d.part!.name, (e.target as HTMLInputElement).checked)} />}</td>
                <td class="mono">{d.name}{d.part && d.part.count > 1 && <span class="dim"> ×{d.part.count}</span>}</td>
                <td class={d.status === 'missing' ? 'bad' : 'dim'}>
                  {d.status === 'part' ? `part("${d.part!.name}")` : d.status === 'module' ? `${d.module}() alone` : d.module ? `not found: no part("${d.name}") or ${d.module}()` : `not found: no part("${d.name}")`}
                </td>
                <td>{d.part ? fmtBox(d.part.bbox) : <span class="dim">{d.status === 'module' ? 'made on export' : '—'}</span>}</td>
                <td class={bad ? 'bad' : mine.length ? 'ok' : 'dim'}>{!mine.length ? '—' : bad ? `✗ ${bad}/${mine.length}` : `✓ ${mine.length}`}</td>
                <td class="dim">{d.export === 'none' ? <span title='"export": "none" in part.json'>not exported</span> : 'in the project zip'}</td>
              </tr>
            )
          })}
        </tbody>
      </table>
      {rest.length > 0 && <div class="dim">Not in part.json (not exported): {rest.map(p => p.name).join(', ')}</div>}
    </>
  )
}

function PartsPanel() {
  const r = shown.value?.result
  const latest = result.value?.ok ? result.value : r // during an error, keep the last good checks
  const hidden = hiddenParts.value
  if (!r) return <div class="empty">No geometry yet.</div>
  const file = active.value
  // a broken part.json is ignored (every part() exports as usual): say why here, not only in the top bar
  const errs = file ? manifestErrors.value.filter(e => e.file === `${file.slice(0, file.lastIndexOf('/') + 1)}part.json`) : []
  const problems = errs.map((e, i) => <div key={i} class="bad">{e.file}: {e.message}</div>)
  if (file && partsByModel.value.has(file)) {
    return (
      <div class="parts">
        {problems}
        <DeclaredParts file={file} r={r} checks={latest?.checks ?? []} />
        <Checks checks={latest?.checks ?? []} />
      </div>
    )
  }
  return (
    <div class="parts">
      {problems}
      <table>
        <thead><tr><th /><th>part</th><th>size (mm)</th><th>volume</th><th>bodies</th><th /></tr></thead>
        <tbody>
          {r.parts.map(p => (
            <tr key={p.name}>
              <td><input type="checkbox" aria-label={`show ${p.name}`} checked={!hidden.has(p.name)} onChange={e => setPartShown(p.name, (e.target as HTMLInputElement).checked)} /></td>
              <td class="mono">{p.name}{p.count > 1 && <span class="dim"> ×{p.count}</span>}</td>
              <td>{fmtBox(p.bbox)}</td>
              <td>{(p.volume / 1000).toFixed(2)} cm³</td>
              <td class={(bodies.value[p.name] ?? 0) > 1 ? 'bad' : ''}>{bodies.value[p.name] ?? '—'}</td>
              <td class="dim">{p.kind}</td>
            </tr>
          ))}
        </tbody>
      </table>
      <Checks checks={latest?.checks ?? []} />
    </div>
  )
}

function Checks({ checks }: { checks: CheckOut[] }) {
  return (
    <>
      <h4>Checks</h4>
      {!checks.length && <div class="dim">No checks. Add <code>check("label", condition);</code> to the file.</div>}
      {checks.map((c, i) => (
        <div key={i} class={`check ${c.pass ? 'ok' : 'bad'}`} onClick={() => goto(c.site)}>
          {c.pass ? '✓' : '✗'} {c.label} <span class="dim">{c.detail}</span>
        </div>
      ))}
    </>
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

// --- areas ------------------------------------------------------------------------

defineArea('editor', { label: 'Code', icon: '✎', single: true, render: () => <div class="editor-area"><EditorPane /></div>, header: () => <EditorHeader /> })
defineArea('viewport', { label: '3D View', icon: '◆', render: l => <ViewPane id={l.id} />, header: l => <ViewHeader id={l.id} /> })
defineArea('files', { label: 'Files', icon: '🗀', render: () => <FileList /> })
defineArea('params', { label: 'Parameters', icon: '⚙', render: () => <div class="params-area"><Params /></div> })
defineArea('instances', { label: 'Instances', icon: '⌥', render: () => <div class="tab-body"><Instances /></div> })
defineArea('ast', { label: 'AST', icon: '⟨⟩', render: () => <div class="tab-body"><AstPanel /></div> })
defineArea('parts', { label: 'Parts & Checks', icon: '✓', render: () => <div class="tab-body"><PartsPanel /></div> })
defineArea('console', { label: 'Console', icon: '›_', render: () => <div class="tab-body"><ConsolePanel /></div> })
defineArea('analysis', { label: 'Analysis', icon: '∿', render: () => <AnalysisPanel /> })
defineArea('outliner', { label: 'Outliner', icon: '☷', render: () => <Outliner /> })
defineArea('bom', { label: 'BOM', icon: '≡', render: () => <BomArea /> })
defineArea('analytics', { label: 'Analytics', icon: '◷', render: () => <AnalyticsArea /> })
defineArea('pcb', { label: 'PCB', icon: '▦', render: l => <PcbArea id={l.id} />, header: l => <PcbHeader id={l.id} /> })
defineArea('schematic', { label: 'Schematic', icon: '⌁', render: l => <SchematicArea id={l.id} />, header: l => <SchematicHeader id={l.id} /> })
defineArea('boardchecks', { label: 'Board Checks', icon: '☑', render: () => <BoardChecksArea /> })
defineArea('circuit', { label: 'Circuit', icon: '⌇', render: () => <CircuitArea />, header: () => <CircuitHeader /> })
defineArea('calculators', { label: 'Calculators', icon: 'Ω', render: () => <CalculatorsArea /> })
defineArea('materials', { label: 'Materials', icon: '◍', render: () => <MaterialsArea /> })

// usage tracking: where time goes, sampled once a second (see usage.ts)
const areaTypeOf = (id: string | null) => {
  let t: string | null = null
  const visit = (n: import('./areas').Node) => { if (n.kind === 'area') { if (n.id === id) t = n.type } else { visit(n.a); visit(n.b) } }
  visit(activeSpace().root)
  return t
}
sampleWith(() => {
  const keys = [`workspace:${activeId.value}`, `theme:${theme.value.label}`]
  const t = areaTypeOf(hovered.value)
  if (t) keys.push(`area:${t}`)
  const vp = hovered.value ? viewports.get(hovered.value) : undefined
  if (vp && hovered.value) {
    const st = viewState(hovered.value).value
    keys.push(`view:${st.display}`, `view:${vp.isOrtho ? 'orthographic' : 'perspective'}`)
    if (st.section) keys.push('view:section')
    if (st.isolated) keys.push('view:local view')
    if (heatmap.value) keys.push(`view:heatmap ${heatmap.value.legend.title}`)
  }
  return keys
})

function EditorHeader() {
  return <span class="mono dim area-file">{active.value ?? 'no file'}{dirty.value && <span class="dot" title="unsaved"> ●</span>}</span>
}

render(<App />, document.getElementById('app')!)
// this module owns WebGL contexts and global listeners: reload the page rather than hot-swap it
import.meta.hot?.accept(() => location.reload())
