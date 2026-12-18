import { beforeAll, beforeEach, describe, expect, test, vi } from 'vitest'

// The real store + project-api, against a fake server that implements the POST /api/project contract
// (create/rename/duplicate/archive) and the /api/files readOnly flag. No worker or DOM.
const fsys = new Map<string, string>()
const posts: Record<string, unknown>[] = []
const sources: { fire: (type: string, data?: unknown) => void }[] = []
const workers: { onmessage: ((e: { data: unknown }) => void) | null }[] = []
const posted: { seq: number }[] = []
let serverReadOnly: boolean | undefined
let projectGate: Promise<void> | null = null // hold a POST in flight, for the busy tests
let store: typeof import('../src/ui/store')
let api: typeof import('../src/ui/project-api')
let chat: typeof import('../src/agent/chat') // carries the `running` signal the project API guards on

const slug = (name: string) => name.toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_+|_+$/g, '')

const requireProject = (dir: string) => {
  if (!fsys.has(`${dir}/project.json`)) throw new Error(`no such project: ${dir}`)
}

function handleProject(body: Record<string, unknown>): Response {
  try {
    switch (body.action) {
      case 'create': {
        const name = String(body.name ?? '')
        if (!name.trim()) throw new Error('name is required')
        const dir = slug(name)
        if (!dir) throw new Error('empty slug')
        if (fsys.has(`${dir}/project.json`)) throw new Error(`already exists: ${dir}`)
        const description = typeof body.description === 'string' ? body.description : ''
        const scad = body.template === 'starter'
          ? `// ${dir}\n$fn = 48;\n\npart("${dir}") cube([20, 20, 10]);\n`
          : `// ${dir}\n$fn = 48;\n\npart("${dir}") cube([20, 20, 10]);\n`
        fsys.set(`${dir}/project.json`, JSON.stringify({ name, description, models: ['.'], lib: [], archived: false }))
        fsys.set(`${dir}/${dir}.scad`, scad)
        return Response.json({ dir })
      }
      case 'rename': {
        const dir = String(body.dir ?? '')
        requireProject(dir)
        const m = JSON.parse(fsys.get(`${dir}/project.json`)!) as Record<string, unknown>
        fsys.set(`${dir}/project.json`, JSON.stringify({ ...m, name: String(body.name) }))
        return Response.json({ dir })
      }
      case 'duplicate': {
        const dir = String(body.dir ?? '')
        requireProject(dir)
        const copy = slug(String(body.name))
        if (!copy || copy === dir) throw new Error('empty slug')
        if (fsys.has(`${copy}/project.json`)) throw new Error(`already exists: ${copy}`)
        for (const f of [...fsys.keys()]) {
          if (f.startsWith(dir + '/')) fsys.set(copy + f.slice(dir.length), fsys.get(f)!)
        }
        const m = JSON.parse(fsys.get(`${copy}/project.json`)!) as Record<string, unknown>
        fsys.set(`${copy}/project.json`, JSON.stringify({ ...m, name: String(body.name), archived: false }))
        return Response.json({ dir: copy })
      }
      case 'archive': {
        const dir = String(body.dir ?? '')
        requireProject(dir)
        const m = JSON.parse(fsys.get(`${dir}/project.json`)!) as Record<string, unknown>
        fsys.set(`${dir}/project.json`, JSON.stringify({ ...m, archived: Boolean(body.archived) }))
        return Response.json({ dir })
      }
      default:
        return new Response(`unknown action: ${String(body.action)}`, { status: 400 })
    }
  } catch (e) {
    return new Response((e as Error).message, { status: 400 })
  }
}

beforeAll(async () => {
  vi.stubGlobal('Worker', class { onmessage = null; constructor() { workers.push(this) } postMessage(m: { seq: number; type?: string }) { if (m.type === 'bodies') return; posted.push(m) } })
  vi.stubGlobal('addEventListener', () => {})
  vi.stubGlobal('document', { hidden: false, createElement: () => ({ href: '', download: '', click() {} }) })
  vi.stubGlobal('location', { hash: '' })
  vi.stubGlobal('history', { replaceState() {} })
  vi.stubGlobal('EventSource', class {
    on = new Map<string, (e: unknown) => void>()
    constructor() { sources.push({ fire: (type, data) => this.on.get(type)?.({ data: JSON.stringify(data) }) }) }
    addEventListener(type: string, f: (e: unknown) => void) { this.on.set(type, f) }
    close() {}
  })
  vi.stubGlobal('fetch', async (u: string, init?: RequestInit) => {
    const url = new URL(u, 'http://x')
    if (url.pathname === '/api/files') {
      const dirs = new Set([...fsys.keys()].flatMap(f => f.split('/').slice(0, -1).map((_, i, a) => a.slice(0, i + 1).join('/'))))
      const snapshot: { files: string[]; dirs: string[]; readOnly?: boolean } = { files: [...fsys.keys()].sort(), dirs: [...dirs].sort() }
      if (serverReadOnly !== undefined) snapshot.readOnly = serverReadOnly
      return Response.json(snapshot)
    }
    if (url.pathname === '/api/project') {
      if (projectGate) await projectGate
      const body = JSON.parse(String(init?.body)) as Record<string, unknown>
      posts.push(body)
      return handleProject(body)
    }
    const p = url.searchParams.get('path')!
    return fsys.has(p) ? new Response(fsys.get(p)) : new Response('no such file', { status: 404 })
  })
  store = await import('../src/ui/store')
  api = await import('../src/ui/project-api')
  chat = await import('../src/agent/chat')
})

const settle = () => new Promise(r => setTimeout(r, 10))

const projectOf = (dir: string) => store.projects.value.find(p => p.dir === dir)

async function cleanTree() {
  store.active.value = null
  store.dirty.value = false
  store.activeProject.value = null
  fsys.clear()
  posts.length = 0
  serverReadOnly = false
  chat.running.value = false
  await store.refreshTree({ reloadManifests: true })
}

beforeEach(async () => {
  await cleanTree()
})

describe('createProduct', () => {
  test('posts {action:"create"} with name/description/template and selects the new project', async () => {
    const dir = await api.createProduct({ name: 'My Gadget', description: 'a thing', template: 'starter' })
    expect(dir).toBe('my_gadget')
    expect(posts).toEqual([{ action: 'create', name: 'My Gadget', description: 'a thing', template: 'starter' }])
    expect(fsys.has('my_gadget/project.json')).toBe(true)
    expect(store.activeProject.value).toBe('my_gadget')
    expect(store.active.value).toBe('my_gadget/my_gadget.scad')
    expect(store.projects.value.map(p => p.dir)).toContain('my_gadget')
    expect(projectOf('my_gadget')).toMatchObject({ name: 'My Gadget', archived: false })
    // template is optional: omitted fields are not sent
    await api.createProduct({ name: 'second' })
    expect(posts.at(-1)).toEqual({ action: 'create', name: 'second' })
    expect(store.activeProject.value).toBe('second')
  })

  test('a server-side 400 rejects with its text and sets operationError', async () => {
    await expect(api.createProduct({ name: '   ' })).rejects.toThrow(/name is required/)
    expect(api.operationError.value).toBe('name is required')
    expect(api.operationBusy.value).toBe(false)
  })
})

describe('renameProduct', () => {
  test('posts {action:"rename"}, reloads the cached name and keeps the selection', async () => {
    fsys.set('ren/project.json', JSON.stringify({ name: 'Before', models: ['.'], lib: [], archived: false }))
    fsys.set('ren/ren.scad', 'cube(1);')
    await store.refreshTree({ reloadManifests: true })
    store.activeProject.value = 'ren'
    await api.renameProduct('ren', 'After')
    expect(posts).toEqual([{ action: 'rename', dir: 'ren', name: 'After' }])
    expect(store.activeProject.value).toBe('ren') // selection maintained
    expect(projectOf('ren')).toMatchObject({ dir: 'ren', name: 'After' })
    expect(fsys.has('ren/project.json')).toBe(true) // folder never moved
  })
})

describe('duplicateProduct', () => {
  test('posts {action:"duplicate"}, copies the subtree and selects the copy', async () => {
    fsys.set('orig/project.json', JSON.stringify({ name: 'Original', models: ['.'], lib: [], archived: false }))
    fsys.set('orig/orig.scad', 'cube(1);')
    fsys.set('orig/notes.md', '# notes')
    await store.refreshTree({ reloadManifests: true })
    const copy = await api.duplicateProduct('orig', 'Copy')
    expect(copy).toBe('copy')
    expect(posts).toEqual([{ action: 'duplicate', dir: 'orig', name: 'Copy' }])
    expect(fsys.get('copy/orig.scad')).toBe('cube(1);') // byte-identical copy
    expect(fsys.get('copy/notes.md')).toBe('# notes')
    expect(fsys.get('copy/project.json')).toContain('"name":"Copy"')
    expect(JSON.parse(fsys.get('copy/project.json')!)).toMatchObject({ name: 'Copy', archived: false })
    expect(store.activeProject.value).toBe('copy')
    expect(projectOf('copy')).toMatchObject({ archived: false })
    expect(fsys.has('orig/project.json')).toBe(true) // source preserved
  })
})

describe('setProductArchived', () => {
  const seed = async () => {
    fsys.set('arch/project.json', JSON.stringify({ name: 'Arch', models: ['.'], lib: [], archived: false }))
    fsys.set('arch/arch.scad', 'cube(1);')
    await store.refreshTree({ reloadManifests: true })
  }

  test('posts {action:"archive"} and marks the project archived', async () => {
    await seed()
    await api.setProductArchived('arch', true)
    expect(posts).toEqual([{ action: 'archive', dir: 'arch', archived: true }])
    expect(projectOf('arch')!.archived).toBe(true)
  })

  test('archiving the active project deselects it; restore keeps the deselected state', async () => {
    await seed()
    store.activeProject.value = 'arch'
    await api.setProductArchived('arch', true)
    expect(store.activeProject.value).toBeNull()
    await api.setProductArchived('arch', false)
    expect(projectOf('arch')!.archived).toBe(false)
    expect(store.activeProject.value).toBeNull() // restore does not auto-select
  })

  test('archiving a non-active project leaves the selection alone', async () => {
    await seed()
    store.activeProject.value = null
    await api.setProductArchived('arch', true)
    expect(store.activeProject.value).toBeNull()
  })
})

describe('guards', () => {
  const ensureClean = () => { store.dirty.value = false; store.active.value = null }

  test('every mutation refuses while the editor has unsaved edits; nothing is posted', async () => {
    store.dirty.value = true
    store.active.value = 'chip.scad'
    await expect(api.createProduct({ name: 'x' })).rejects.toThrow(/unsaved changes to chip.scad/)
    await expect(api.renameProduct('a', 'b')).rejects.toThrow(/unsaved changes/)
    await expect(api.duplicateProduct('a', 'b')).rejects.toThrow(/unsaved changes/)
    await expect(api.setProductArchived('a', true)).rejects.toThrow(/unsaved changes/)
    expect(posts).toEqual([])
    expect(api.operationError.value).toMatch(/unsaved changes/)
    ensureClean()
  })

  test('a read-only server rejects with a clear error; nothing is posted', async () => {
    serverReadOnly = true
    await store.refreshTree()
    expect(store.projectActionsAvailable.value).toBe(false)
    await expect(api.createProduct({ name: 'x' })).rejects.toThrow(/not available/)
    await expect(api.renameProduct('a', 'b')).rejects.toThrow(/not available/)
    await expect(api.duplicateProduct('a', 'b')).rejects.toThrow(/not available/)
    await expect(api.setProductArchived('a', true)).rejects.toThrow(/not available/)
    expect(posts).toEqual([])
    expect(api.operationError.value).toBe('project actions are not available on this server')
  })

  test('an old server without the readOnly flag means the actions are unavailable', async () => {
    serverReadOnly = undefined
    await store.refreshTree()
    expect(store.projectActionsAvailable.value).toBe(false)
    await expect(api.createProduct({ name: 'x' })).rejects.toThrow(/not available/)
    expect(posts).toEqual([])
  })

  test('a server 400 propagates for rename/duplicate/archive', async () => {
    await expect(api.renameProduct('nope', 'x')).rejects.toThrow(/no such project/)
    await expect(api.duplicateProduct('nope', 'x')).rejects.toThrow(/no such project/)
    await expect(api.setProductArchived('nope', true)).rejects.toThrow(/no such project/)
    expect(api.operationError.value).toBe('no such project: nope')
  })
})

describe('operationBusy', () => {
  test('is true while an operation is in flight and false after; a second mutation is refused', async () => {
    let release!: () => void
    projectGate = new Promise<void>(r => { release = r })
    const first = api.createProduct({ name: 'one' })
    await settle()
    expect(api.operationBusy.value).toBe(true)
    await expect(api.createProduct({ name: 'two' })).rejects.toThrow(/already running/)
    release()
    projectGate = null
    await first
    expect(api.operationBusy.value).toBe(false)
    expect(api.operationError.value).toBeNull()
    expect(store.activeProject.value).toBe('one')
  })
})

describe('agent running guard', () => {
  test('every mutation refuses while the agent is running; nothing is posted', async () => {
    chat.running.value = true
    await expect(api.createProduct({ name: 'x' })).rejects.toThrow(/agent is working/)
    await expect(api.renameProduct('a', 'b')).rejects.toThrow(/agent is working/)
    await expect(api.duplicateProduct('a', 'b')).rejects.toThrow(/agent is working/)
    await expect(api.setProductArchived('a', true)).rejects.toThrow(/agent is working/)
    expect(posts).toEqual([])
    expect(api.operationError.value).toMatch(/agent is working/)
    expect(api.operationBusy.value).toBe(false) // the guard refused before any POST; nothing was left mid-flight
  })

  test('mutations succeed again once the agent finishes', async () => {
    chat.running.value = true
    await expect(api.createProduct({ name: 'blocked' })).rejects.toThrow(/agent is working/)
    chat.running.value = false
    const dir = await api.createProduct({ name: 'after' })
    expect(dir).toBe('after')
    expect(posts).toEqual([{ action: 'create', name: 'after' }])
    expect(store.activeProject.value).toBe('after')
  })
})
