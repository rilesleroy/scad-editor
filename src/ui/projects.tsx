// Project sidebar (worker E): search, Active/Archived filter, All files row, selection, lifecycle
// menu and accessible forms (create/rename/duplicate/archive/restore) with inline errors, pending
// states, Escape/focus cleanup. Uses worker D's project-api and store signals; no backend calls
// are made here. `children` is the existing file list (FileList) rendered below the project list.
import { signal } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { activeProject, flash, projectActionsAvailable, projects, setActiveProject } from './store'
import type { Project } from './manifest'
import { running } from '../agent/chat'
import { AGENT_RUNNING_MSG, createProduct, duplicateProduct, operationBusy, operationError, renameProduct, setProductArchived, type ProjectTemplate } from './project-api'
import { activateOnKey, loadLS, saveLS } from './util'
import './projects.css'

/** Sidebar collapsed, persisted. The shell may read this to reposition panes. */
export const sidebarCollapsed = signal(loadLS('scad.sidebar.collapsed', false))

const busyUI = () => running.value || operationBusy.value

// --- dialog state (module-level signals) -------------------------------------
const createOpen = signal(false)
const renameTarget = signal<Project | null>(null)
const duplicateTarget = signal<Project | null>(null)
const archiveTarget = signal<Project | null>(null)
const restoreTarget = signal<Project | null>(null)

/** Open the "New project" dialog; the topbar/command action (worker F) calls this. Refuses while the
 *  agent is running (the project API refuses too — this is just a sooner, clearer notice), while
 *  another lifecycle operation is in flight, or on a read-only server. The form's submit goes through
 *  createProduct, whose guards are authoritative regardless of how the dialog was opened. */
export function openCreateProject() {
  if (running.value) { flash(AGENT_RUNNING_MSG); return }
  if (operationBusy.value) { flash('another project operation is already running'); return }
  if (!projectActionsAvailable.value) { flash('this server is read-only; project creation is unavailable'); return }
  createOpen.value = true
}

const NAME_MAX = 120
const DESC_MAX = 2000

// --- shared dialog chrome -----------------------------------------------------
function Modal({ label, onClose, children, wide, busy }: { label: string; onClose: () => void; children: ComponentChildren; wide?: boolean; busy?: boolean }) {
  const box = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const prev = document.activeElement as HTMLElement | null
    const boxEl = box.current
    if (boxEl) {
      // Prefer an autoFocus control; only fall back to the container so the
      // container focus never steals from the input the dialog means to focus.
      ;(boxEl.querySelector<HTMLElement>('[autofocus]') ?? boxEl).focus()
    }
    return () => { prev?.focus?.() }
  }, [])
  const onKeyDown = (e: KeyboardEvent) => {
    if (e.key === 'Escape') { e.stopPropagation(); if (busy) return; onClose(); return }
    if (e.key !== 'Tab') return
    const el = box.current
    if (!el) return
    const visible = (n: HTMLElement) => !!(n.offsetWidth || n.offsetHeight || n.getClientRects().length)
    const focusables = [...el.querySelectorAll<HTMLElement>('button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), a[href], [tabindex]:not([tabindex="-1"])')]
      .filter(visible)
    if (!focusables.length) return
    const first = focusables[0]
    const last = focusables[focusables.length - 1]
    const active = document.activeElement
    if (active === el) {
      // Focus sits on the dialog container (no autoFocus control): start the
      // cycle at the first control; Shift+Tab wraps to the last.
      ;(e.shiftKey ? last : first).focus()
      e.preventDefault()
      return
    }
    if (e.shiftKey && active === first) { last.focus(); e.preventDefault() }
    else if (!e.shiftKey && active === last) { first.focus(); e.preventDefault() }
  }
  return (
    <div class="modal-bg pj-bg" onClick={busy ? undefined : onClose} onKeyDown={onKeyDown}>
      <div class={`pj-dialog ${wide ? 'wide' : ''}`} role="dialog" aria-modal="true" aria-label={label} tabIndex={-1} ref={box} onClick={e => e.stopPropagation()}>
        {children}
      </div>
    </div>
  )
}

function DialogHead({ title, onClose, disabled }: { title: string; onClose: () => void; disabled?: boolean }) {
  return (
    <div class="pj-dialog-head">
      <h3>{title}</h3>
      <span class="grow" />
      <button type="button" class="pj-x" title="Close (Esc)" aria-label="Close dialog" onClick={onClose} disabled={disabled}>✕</button>
    </div>
  )
}

function Err({ msg }: { msg: string | null }) {
  return msg ? <div class="pj-error" role="alert">{msg}</div> : null
}

function Foot({ busy, busyLabel, submitLabel, onCancel }: { busy: boolean; busyLabel: string; submitLabel: string; onCancel: () => void }) {
  return (
    <div class="pj-dialog-foot">
      <button type="button" onClick={onCancel} disabled={busy}>Cancel</button>
      <button type="submit" class="primary" disabled={busy}>{busy ? busyLabel : submitLabel}</button>
    </div>
  )
}

// --- forms --------------------------------------------------------------------
function CreateDialog() {
  const [name, setName] = useState('')
  const [desc, setDesc] = useState('')
  const [tpl, setTpl] = useState<ProjectTemplate>('blank')
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const close = () => { createOpen.value = false }
  const submit = async (e: Event) => {
    e.preventDefault()
    const n = name.trim()
    if (!n) return setError('Enter a project name.')
    if (n.length > NAME_MAX) return setError(`Name must be ${NAME_MAX} characters or fewer.`)
    if (desc.length > DESC_MAX) return setError(`Description must be ${DESC_MAX} characters or fewer.`)
    setBusy(true); setError(null)
    try {
      await createProduct({ name: n, description: desc.trim() || undefined, template: tpl })
      close()
    } catch (err) {
      setError((err as Error).message || 'Could not create the project.')
    } finally {
      setBusy(false)
    }
  }
  return (
    <Modal label="New project" onClose={close} busy={busy}>
      <form onSubmit={submit}>
        <DialogHead title="New project" onClose={close} disabled={busy} />
        <div class="pj-dialog-body">
          <label class="pj-field">
            <span class="pj-label">Name</span>
            <input value={name} onInput={e => setName((e.target as HTMLInputElement).value)} placeholder="e.g. enclosure_v2" autoFocus maxLength={NAME_MAX} disabled={busy} />
          </label>
          <label class="pj-field">
            <span class="pj-label">Description (optional)</span>
            <textarea rows={3} value={desc} onInput={e => setDesc((e.target as HTMLTextAreaElement).value)} placeholder="What this project is for" maxLength={DESC_MAX} disabled={busy} />
          </label>
          <fieldset class="pj-tpl">
            <legend class="pj-label">Start from</legend>
            <label class={tpl === 'blank' ? 'on' : ''}>
              <span><input type="radio" name="tpl" checked={tpl === 'blank'} onChange={() => setTpl('blank')} disabled={busy} /> Blank</span>
              <span class="dim">A single empty model file.</span>
            </label>
            <label class={tpl === 'starter' ? 'on' : ''}>
              <span><input type="radio" name="tpl" checked={tpl === 'starter'} onChange={() => setTpl('starter')} disabled={busy} /> Starter</span>
              <span class="dim">A parametric cube/box scaffold you can edit.</span>
            </label>
          </fieldset>
          <Err msg={error} />
        </div>
        <Foot busy={busy} busyLabel="Creating…" submitLabel="Create project" onCancel={close} />
      </form>
    </Modal>
  )
}

function RenameDialog({ target }: { target: Project }) {
  const [name, setName] = useState(target.name)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const close = () => { renameTarget.value = null }
  const submit = async (e: Event) => {
    e.preventDefault()
    const n = name.trim()
    if (!n) return setError('Enter a name.')
    if (n.length > NAME_MAX) return setError(`Name must be ${NAME_MAX} characters or fewer.`)
    setBusy(true); setError(null)
    try {
      await renameProduct(target.dir, n)
      close()
    } catch (err) {
      setError((err as Error).message || 'Could not rename the project.')
    } finally {
      setBusy(false)
    }
  }
  return (
    <Modal label="Rename project" onClose={close} busy={busy}>
      <form onSubmit={submit}>
        <DialogHead title={`Rename “${target.name}”`} onClose={close} disabled={busy} />
        <div class="pj-dialog-body">
          <p class="pj-note">Only the display name changes; the folder <span class="mono">{target.dir}</span> keeps its name and stays where it is.</p>
          <label class="pj-field">
            <span class="pj-label">Name</span>
            <input value={name} onInput={e => setName((e.target as HTMLInputElement).value)} autoFocus maxLength={NAME_MAX} disabled={busy} />
          </label>
          <Err msg={error} />
        </div>
        <Foot busy={busy} busyLabel="Renaming…" submitLabel="Rename" onCancel={close} />
      </form>
    </Modal>
  )
}

function DuplicateDialog({ target }: { target: Project }) {
  const [name, setName] = useState(`${target.name} copy`)
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const close = () => { duplicateTarget.value = null }
  const submit = async (e: Event) => {
    e.preventDefault()
    const n = name.trim()
    if (!n) return setError('Enter a name for the copy.')
    if (n.length > NAME_MAX) return setError(`Name must be ${NAME_MAX} characters or fewer.`)
    setBusy(true); setError(null)
    try {
      await duplicateProduct(target.dir, n)
      close()
    } catch (err) {
      setError((err as Error).message || 'Could not duplicate the project.')
    } finally {
      setBusy(false)
    }
  }
  return (
    <Modal label="Duplicate project" onClose={close} busy={busy}>
      <form onSubmit={submit}>
        <DialogHead title={`Duplicate “${target.name}”`} onClose={close} disabled={busy} />
        <div class="pj-dialog-body">
          <p class="pj-note">Copies the project's own files into a new folder. Shared outside libraries stay linked; the original is untouched.</p>
          <label class="pj-field">
            <span class="pj-label">New project name</span>
            <input value={name} onInput={e => setName((e.target as HTMLInputElement).value)} autoFocus maxLength={NAME_MAX} disabled={busy} />
          </label>
          <Err msg={error} />
        </div>
        <Foot busy={busy} busyLabel="Duplicating…" submitLabel="Duplicate" onCancel={close} />
      </form>
    </Modal>
  )
}

function ArchiveDialog({ target }: { target: Project }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const close = () => { archiveTarget.value = null }
  const go = async () => {
    setBusy(true); setError(null)
    try {
      await setProductArchived(target.dir, true)
      close()
    } catch (err) {
      setError((err as Error).message || 'Could not archive the project.')
    } finally {
      setBusy(false)
    }
  }
  return (
    <Modal label="Archive project" onClose={close} busy={busy}>
      <div class="pj-dialog-body">
        <p class="pj-note"><b>{target.name}</b> will be hidden from the Active list. Nothing is deleted — its files stay on disk unchanged, and you can restore it from Archived at any time.</p>
        <Err msg={error} />
      </div>
      <div class="pj-dialog-foot">
        <button onClick={close} disabled={busy}>Cancel</button>
        <button class="primary" onClick={go} disabled={busy}>{busy ? 'Archiving…' : 'Archive project'}</button>
      </div>
    </Modal>
  )
}

function RestoreDialog({ target }: { target: Project }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const close = () => { restoreTarget.value = null }
  const go = async () => {
    setBusy(true); setError(null)
    try {
      await setProductArchived(target.dir, false)
      close()
    } catch (err) {
      setError((err as Error).message || 'Could not restore the project.')
    } finally {
      setBusy(false)
    }
  }
  return (
    <Modal label="Restore project" onClose={close} busy={busy}>
      <div class="pj-dialog-body">
        <p class="pj-note"><b>{target.name}</b> will appear in the Active list again. Its files were never touched while archived.</p>
        <Err msg={error} />
      </div>
      <div class="pj-dialog-foot">
        <button onClick={close} disabled={busy}>Cancel</button>
        <button class="primary" onClick={go} disabled={busy}>{busy ? 'Restoring…' : 'Restore project'}</button>
      </div>
    </Modal>
  )
}

// --- list rows -----------------------------------------------------------------
function RowMenu({ p, archived }: { p: Project; archived: boolean }) {
  const [open, setOpen] = useState(false)
  const wrap = useRef<HTMLSpanElement>(null)
  useEffect(() => {
    if (!open) return
    const onDoc = (e: MouseEvent) => {
      if (wrap.current && !wrap.current.contains(e.target as Node)) setOpen(false)
    }
    const onEsc = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('mousedown', onDoc)
    document.addEventListener('keydown', onEsc)
    return () => {
      document.removeEventListener('mousedown', onDoc)
      document.removeEventListener('keydown', onEsc)
    }
  }, [open])
  const off = busyUI() || !projectActionsAvailable.value
  return (
    <span class="pj-menu-wrap" ref={wrap}>
      <button class="pj-menu-btn" title="Project actions" aria-haspopup="menu" aria-expanded={open}
        onClick={e => { e.stopPropagation(); setOpen(!open) }} disabled={busyUI()}>⋯</button>
      {open && (
        <span class="pj-menu" role="menu" onClick={e => e.stopPropagation()}>
          <button role="menuitem" disabled={off} onClick={() => { setOpen(false); renameTarget.value = p }}>Rename…</button>
          <button role="menuitem" disabled={off} onClick={() => { setOpen(false); duplicateTarget.value = p }}>Duplicate…</button>
          {archived
            ? <button role="menuitem" disabled={off} onClick={() => { setOpen(false); restoreTarget.value = p }}>Restore</button>
            : <button role="menuitem" disabled={off} onClick={() => { setOpen(false); archiveTarget.value = p }}>Archive…</button>}
        </span>
      )}
    </span>
  )
}

function ProjectRow({ p }: { p: Project }) {
  const archived = !!p.archived
  const selected = activeProject.value === p.dir
  const off = busyUI()
  const pick = () => { if (!off) setActiveProject(p.dir) }
  return (
    <div class={`pj-row ${selected ? 'selected' : ''} ${archived ? 'archived' : ''}`}
      tabIndex={0} role="button" aria-pressed={selected} title={p.dir}
      onClick={pick} onKeyDown={activateOnKey(pick)}>
      <span class="pj-name">{p.name}</span>
      {archived && <span class="pj-badge">archived</span>}
      <span class="pj-dir">{p.dir}</span>
      <RowMenu p={p} archived={archived} />
    </div>
  )
}

function AllFilesRow() {
  const selected = activeProject.value === null
  const off = busyUI()
  const pick = () => { if (!off) setActiveProject(null) }
  return (
    <div class={`pj-row ${selected ? 'selected' : ''}`} tabIndex={0} role="button" aria-pressed={selected}
      onClick={pick} onKeyDown={activateOnKey(pick)}>
      <span class="pj-name">All files</span>
      <span class="pj-dir">whole workspace</span>
    </div>
  )
}

// --- sidebar-------------------------------------------------------------------
export function ProjectSidebar({ children }: { children?: ComponentChildren }) {
  const [q, setQ] = useState('')
  const [mode, setMode] = useState<'all' | 'active' | 'archived'>('active')
  const [width, setWidth] = useState(() => loadLS<number>('scad.sidebar.width', 280))
  const aside = useRef<HTMLElement>(null)
  const coll = sidebarCollapsed.value

  useEffect(() => {
    const el = aside.current
    if (!el) return
    // Only apply the user-resized width while expanded; the collapsed width is
    // CSS-driven (an inline width would pin the rail at the full expanded width).
    el.style.width = coll ? '' : `${width}px`
    el.classList.toggle('collapsed', coll)
  }, [width, coll])

  const ql = q.trim().toLowerCase()
  const list = projects.value.filter(p => {
    if (mode === 'active' && p.archived) return false
    if (mode === 'archived' && !p.archived) return false
    if (!ql) return true
    return p.name.toLowerCase().includes(ql) || p.dir.toLowerCase().includes(ql)
  })

  const toggleCollapse = () => {
    const v = !sidebarCollapsed.value
    sidebarCollapsed.value = v
    saveLS('scad.sidebar.collapsed', v)
  }
  const startDrag = (e: PointerEvent) => {
    e.preventDefault()
    const sx = e.clientX
    const sw = width
    const mv = (ev: PointerEvent) => {
      const w = Math.min(460, Math.max(200, sw + ev.clientX - sx))
      setWidth(w); saveLS('scad.sidebar.width', w)
    }
    const up = () => {
      window.removeEventListener('pointermove', mv)
      window.removeEventListener('pointerup', up)
    }
    window.addEventListener('pointermove', mv)
    window.addEventListener('pointerup', up)
  }
  const onResizerKey = (e: KeyboardEvent) => {
    const d = e.key === 'ArrowRight' ? 10 : e.key === 'ArrowLeft' ? -10 : 0
    if (!d) return
    e.preventDefault()
    const w = Math.min(460, Math.max(200, width + d))
    setWidth(w); saveLS('scad.sidebar.width', w)
  }

  const lifecycleOff = busyUI() || !projectActionsAvailable.value

  return (
    <aside class="project-sidebar" ref={aside} aria-label="Projects and files">
      <div class="pj-body">
        <div class="pj-head">
          <h2 class="pj-title">Projects</h2>
          <button class="pj-new" disabled={lifecycleOff} onClick={() => { createOpen.value = true }} title="New project">+ New</button>
          <button class="pj-x" title="Collapse sidebar" aria-label="Collapse sidebar" onClick={toggleCollapse}>◀</button>
        </div>
        {!projectActionsAvailable.value && (
          <div class="pj-status bad" role="status">This server is read-only; project management is unavailable.</div>
        )}
        <div class="pj-search">
          <input type="search" placeholder="Search projects…" aria-label="Search projects"
            value={q} onInput={e => setQ((e.target as HTMLInputElement).value)} />
        </div>
        <div class="pj-filter" role="group" aria-label="Project visibility">
          <button class={`pj-chip ${mode === 'all' ? 'on' : ''}`} onClick={() => setMode('all')}>All</button>
          <button class={`pj-chip ${mode === 'active' ? 'on' : ''}`} onClick={() => setMode('active')}>Active</button>
          <button class={`pj-chip ${mode === 'archived' ? 'on' : ''}`} onClick={() => setMode('archived')}>Archived</button>
        </div>
        <div class="pj-list">
          <AllFilesRow />
          {list.map(p => <ProjectRow key={p.dir} p={p} />)}
          {!list.length && <div class="pj-empty dim">No projects match.</div>}
        </div>
        <div class="pj-files">{children}</div>
        {operationError.value && <div class="pj-status bad" role="alert">{operationError.value}</div>}
        {operationBusy.value && <div class="pj-status" role="status">Working…</div>}
      </div>
      <div class="pj-collapsed-bar">
        <button class="pj-x" title="Expand sidebar" aria-label="Expand sidebar" onClick={toggleCollapse}>▶</button>
      </div>
      <div class="pj-resizer" role="separator" aria-label="Resize project sidebar" aria-orientation="vertical"
        aria-valuenow={width} aria-valuemin={200} aria-valuemax={460}
        tabIndex={0} onPointerDown={startDrag} onKeyDown={onResizerKey} />

      {createOpen.value && <CreateDialog />}
      {renameTarget.value && <RenameDialog target={renameTarget.value} />}
      {duplicateTarget.value && <DuplicateDialog target={duplicateTarget.value} />}
      {archiveTarget.value && <ArchiveDialog target={archiveTarget.value} />}
      {restoreTarget.value && <RestoreDialog target={restoreTarget.value} />}
    </aside>
  )
}
