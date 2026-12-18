// Project lifecycle operations: create / rename / duplicate / archive, against the POST /api/project
// endpoint. Every operation refreshes the tree after success (reloading manifests so cached names and
// archive flags never go stale), refuses to run while the editor holds unsaved edits (nothing is saved
// or discarded implicitly) or while the agent is working (it owns the file tree), and fails with a
// clear error when the server is read-only or predates the endpoint. Errors still reject;
// operationBusy/operationError are for the UI.
import { signal } from '@preact/signals'
import { running } from '../agent/chat'
import { active, activeProject, dirty, projectActionsAvailable, refreshTree, setActiveProject } from './store'

/** Shown (and thrown) when a project mutation is refused because the agent is working: the agent
 *  owns the file tree while it runs, so a lifecycle POST would race its edits or be overwritten. */
export const AGENT_RUNNING_MSG = 'the agent is working; wait for it to finish before changing projects'

export type ProjectTemplate = 'blank' | 'starter'

/** True while a lifecycle operation is in flight (the UI disables its controls). */
export const operationBusy = signal(false)
/** The message of the last failed operation; null while nothing has failed. Errors still reject. */
export const operationError = signal<string | null>(null)

const unavailable = () => new Error('project actions are not available on this server')

async function post(body: Record<string, unknown>): Promise<string> {
  const r = await fetch('/api/project', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  if (!r.ok) throw new Error(await r.text())
  const j = (await r.json()) as { dir?: unknown }
  if (typeof j?.dir !== 'string') throw new Error('server returned no project dir')
  return j.dir
}

async function run<T>(fn: () => Promise<T>): Promise<T> {
  if (operationBusy.value) throw new Error('another project operation is already running')
  if (running.value) {
    // set operationError too, so the sidebar shows the refusal even when the dialog that hit the
    // guard is already open (the UI's own openCreateProject notice doesn't run then)
    operationError.value = AGENT_RUNNING_MSG
    throw new Error(AGENT_RUNNING_MSG)
  }
  operationBusy.value = true
  operationError.value = null
  try {
    return await fn()
  } catch (e) {
    operationError.value = (e as Error).message
    throw e
  } finally {
    operationBusy.value = false
  }
}

/** Refuse any project mutation while the editor holds unsaved edits: no implicit save or discard. */
function guardClean() {
  if (dirty.value) {
    throw new Error(active.value ? `save or discard unsaved changes to ${active.value} first` : 'save or discard unsaved changes first')
  }
}

/** Create a new project; returns its dir and selects it. */
export async function createProduct(input: { name: string; description?: string; template?: ProjectTemplate }): Promise<string> {
  return run(async () => {
    if (!projectActionsAvailable.value) throw unavailable()
    guardClean()
    const dir = await post({ action: 'create', name: input.name, description: input.description, template: input.template })
    await refreshTree({ reloadManifests: true })
    await setActiveProject(dir)
    return dir
  })
}

/** Rename a project (its folder stays put; the name field changes); selection is maintained. */
export async function renameProduct(dir: string, name: string): Promise<void> {
  await run(async () => {
    if (!projectActionsAvailable.value) throw unavailable()
    guardClean()
    await post({ action: 'rename', dir, name })
    await refreshTree({ reloadManifests: true })
  })
}

/** Duplicate a project; returns the copy's dir and selects it. */
export async function duplicateProduct(dir: string, name: string): Promise<string> {
  return run(async () => {
    if (!projectActionsAvailable.value) throw unavailable()
    guardClean()
    const copy = await post({ action: 'duplicate', dir, name })
    await refreshTree({ reloadManifests: true })
    await setActiveProject(copy)
    return copy
  })
}

/** Archive (hide) or restore a project; archiving the active project deselects it without touching buffers. */
export async function setProductArchived(dir: string, archived: boolean): Promise<void> {
  await run(async () => {
    if (!projectActionsAvailable.value) throw unavailable()
    guardClean()
    await post({ action: 'archive', dir, archived })
    await refreshTree({ reloadManifests: true })
    if (archived && activeProject.value === dir) await setActiveProject(null)
  })
}
