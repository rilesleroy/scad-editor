import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { Readable } from 'node:stream'
import { afterEach, beforeEach, describe, expect, test } from 'vitest'
import { scadFiles } from '../server/plugin'
import { PROJECT_TEMPLATES, duplicateProject } from '../server/projects'

// Drives the plugin's /api middleware (the real route + real filesystem on a scratch
// root), so the lifecycle contract is exercised end to end, not as a description.
let tmp: string, root: string, keyFile: string
let api: (req: unknown, res: unknown) => Promise<void>

beforeEach(() => {
  tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'scad-project-')))
  root = path.join(tmp, 'root')
  fs.mkdirSync(root)
  keyFile = path.join(tmp, 'cfg', 'keys.json')
  const handlers: Record<string, (req: unknown, res: unknown) => Promise<void>> = {}
  const watcher = { add() {}, on() { return watcher } }
  const server = { watcher, ws: { send() {} }, middlewares: { use: (p: string, h: (req: unknown, res: unknown) => Promise<void>) => { handlers[p] = h } } }
  ;(scadFiles(root, keyFile).configureServer as (s: unknown) => void)(server)
  api = handlers['/api']
})
afterEach(() => { fs.rmSync(tmp, { recursive: true, force: true }) })

async function call(method: string, url: string, data = '', headers: Record<string, string> = {}) {
  const req = Object.assign(Readable.from([Buffer.from(data)]), { method, url, headers: { host: 'localhost:5173', ...headers } })
  const out = { status: 200, body: '' }
  let ended = () => {}
  const done = new Promise<void>(r => { ended = r })
  const res = { set statusCode(s: number) { out.status = s }, setHeader() {}, on() {}, write() {}, end(b?: unknown) { out.body = String(b ?? ''); ended() }, headersSent: false }
  await api(req as never, res as never)
  await done
  return out
}
const post = (body: unknown) => call('POST', '/project', JSON.stringify(body))
const read = (p: string) => fs.readFileSync(path.join(root, p), 'utf8')
const exists = (p: string) => fs.existsSync(path.join(root, p))
const stagingLeftovers = () => fs.readdirSync(root).filter(n => n.startsWith('.scad-staging'))
const top = () => fs.readdirSync(root).sort()

function fixtureSource() {
  for (const d of ['widget/parts', 'widget/common', 'widget/models/deep', 'widget/.hidden', 'widget/node_modules', 'shared']) fs.mkdirSync(path.join(root, d), { recursive: true })
  fs.writeFileSync(path.join(root, 'widget/project.json'), JSON.stringify({ name: 'Widget One', description: 'd', archived: true, models: ['.'], lib: ['../shared'], custom: 42 }))
  fs.writeFileSync(path.join(root, 'widget/widget.scad'), 'include <parts/a.scad>\ncube(10);\n')
  fs.writeFileSync(path.join(root, 'widget/parts/a.scad'), 'include <../common/util.scad>\nmodule a() {}\n')
  fs.writeFileSync(path.join(root, 'widget/common/util.scad'), 'module util() {}\n')
  fs.writeFileSync(path.join(root, 'widget/helper.scad'), 'module helper() {}\n')
  fs.writeFileSync(path.join(root, 'widget/rootref.scad'), 'include <widget/helper.scad>\n// include <widget/helper.scad> stays in a comment\nnote = "include <widget/helper.scad>";\n')
  fs.writeFileSync(path.join(root, 'widget/rootref2.scad'), 'include <../widget/helper.scad>\n')
  fs.writeFileSync(path.join(root, 'widget/models/deep/b.scad'), 'include <../../../widget/common/util.scad>\nmodule b() cube(1);\n')
  fs.writeFileSync(path.join(root, 'widget/bin.dat'), Buffer.from([0, 1, 2, 3, 254, 255]))
  fs.writeFileSync(path.join(root, 'widget/img.png'), Buffer.from([137, 80, 78, 71, 1, 2, 3]))
  fs.writeFileSync(path.join(root, 'widget/.hidden/secret.txt'), 'nope')
  fs.writeFileSync(path.join(root, 'widget/node_modules/x.js'), 'nope')
  fs.writeFileSync(path.join(root, 'shared/lib.scad'), 'module lib() {}\n')
  fs.writeFileSync(path.join(root, 'shared/lib3d.stl'), 'stl')
}
const sourceManifestBefore = () => fs.readFileSync(path.join(root, 'widget/project.json'))

describe('project lifecycle API (Node contract)', () => {
  test('GET /api/files advertises readOnly:false so the client enables lifecycle', async () => {
    const r = await call('GET', '/files')
    expect(r.status).toBe(200)
    expect(JSON.parse(r.body)).toMatchObject({ root, readOnly: false })
  })

  test('create: blank template publishes slug dir with manifest and comment-only scad, token never raw name', async () => {
    const r = await post({ action: 'create', name: 'My Widget' })
    expect(r.status).toBe(200)
    expect(JSON.parse(r.body)).toEqual({ dir: 'my_widget' })
    expect(JSON.parse(read('my_widget/project.json'))).toEqual({ name: 'My Widget', description: '', archived: false, models: ['.'], lib: [] })
    const scad = read('my_widget/my_widget.scad')
    expect(scad).toBe(PROJECT_TEMPLATES.blank.scad.replaceAll('__NAME__', 'my_widget'))
    expect(scad).not.toContain('My Widget')
    expect(top()).toEqual(['my_widget'])
  })

  test('create: starter template carries the parametric scaffold verbatim', async () => {
    const r = await post({ action: 'create', name: 'Gear Box', template: 'starter' })
    expect(r.status).toBe(200)
    expect(read('gear_box/gear_box.scad')).toBe(PROJECT_TEMPLATES.starter.scad.replaceAll('__NAME__', 'gear_box'))
  })

  test('create: description kept, name trimmed; whitespace-only and overlong rejected', async () => {
    expect(await post({ action: 'create', name: '  W  ', description: ' hello ' })).toMatchObject({ status: 200 })
    expect(JSON.parse(read('w/project.json'))).toMatchObject({ name: 'W', description: ' hello ' })
    expect((await post({ action: 'create', name: '   ' })).status).toBe(400)
    expect((await post({ action: 'create', name: 'x'.repeat(121) })).status).toBe(400)
    expect(await post({ action: 'create', name: 'x'.repeat(120) })).toMatchObject({ status: 200 })
    expect(top()).toEqual(['w', 'x'.repeat(120)])
  })

  test('create: slug must be non-empty ASCII; Unicode-only names are rejected', async () => {
    expect((await post({ action: 'create', name: '!!!' })).status).toBe(400)
    expect((await post({ action: 'create', name: '按钮' })).status).toBe(400)
    expect((await post({ action: 'create', name: 'Café' })).status).toBe(200) // caf is still an ASCII slug
    expect(top()).toEqual(['caf'])
  })

  test('create: invalid template, overlong description and non-string description fail before any mutation', async () => {
    expect((await post({ action: 'create', name: 'x', template: 'weird' })).status).toBe(400)
    expect((await post({ action: 'create', name: 'x', description: 'y'.repeat(2001) })).status).toBe(400)
    expect((await post({ action: 'create', name: 'x', description: 5 })).status).toBe(400)
    expect(top()).toEqual([])
  })

  test('create: case-insensitive collision with any root entry is rejected, project dirs included', async () => {
    fs.mkdirSync(path.join(root, 'my_widget'))
    expect(await post({ action: 'create', name: 'My Widget' })).toEqual({ status: 400, body: 'my_widget already exists' })
    fs.rmSync(path.join(root, 'my_widget'), { recursive: true })
    fs.writeFileSync(path.join(root, 'MY_WIDGET'), 'file')
    expect((await post({ action: 'create', name: 'My Widget' })).status).toBe(400)
    expect(fs.readFileSync(path.join(root, 'MY_WIDGET'), 'utf8')).toBe('file')
  })

  test('create: invalid actions and bodies fail with 400 text, matching the API convention', async () => {
    for (const body of [{}, { action: 'explode' }, { action: 'create' }, [], 'nope', 7]) {
      const r = await post(body)
      expect(r.status).toBe(400)
      expect(r.body).toBeTruthy()
    }
    expect(top()).toEqual([])
  })

  test('the Host gate still protects POST /api/project', async () => {
    const r = await call('POST', '/project', JSON.stringify({ action: 'create', name: 'x' }), { host: 'evil.example:5173' })
    expect(r).toEqual({ status: 403, body: 'forbidden' })
  })

  test('rename: changes only the manifest name, keeps folder, scad and every other field', async () => {
    fixtureSource()
    const r = await post({ action: 'rename', dir: 'widget', name: '  Widget Deluxe  ' })
    expect(r.status).toBe(200)
    expect(JSON.parse(r.body)).toEqual({ dir: 'widget' })
    expect(JSON.parse(read('widget/project.json'))).toEqual({ name: 'Widget Deluxe', description: 'd', archived: true, models: ['.'], lib: ['../shared'], custom: 42 })
    expect(exists('widget/widget.scad')).toBe(true)
    expect(fs.existsSync(path.join(root, 'widget_deluxe'))).toBe(false) // folder never moves
    expect(read('widget/widget.scad')).toBe('include <parts/a.scad>\ncube(10);\n')
  })

  test('rename: invalid name leaves the manifest untouched', async () => {
    fixtureSource()
    const before = sourceManifestBefore()
    expect((await post({ action: 'rename', dir: 'widget', name: '   ' })).status).toBe(400)
    expect((await post({ action: 'rename', dir: 'widget', name: 'x'.repeat(121) })).status).toBe(400)
    expect(fs.readFileSync(path.join(root, 'widget/project.json'))).toEqual(before)
  })

  test('rename/archive/duplicate reject non-project dirs, traversal and symlinked folders', async () => {
    fs.mkdirSync(path.join(root, 'plain'))
    fs.writeFileSync(path.join(root, 'plain/thing.scad'), 'cube(1);')
    expect((await post({ action: 'rename', dir: 'plain', name: 'x' })).status).toBe(400)
    expect((await post({ action: 'archive', dir: 'plain', archived: true })).status).toBe(400)
    expect((await post({ action: 'duplicate', dir: 'plain', name: 'x' })).status).toBe(400)
    for (const dir of ['', '.', '..', 'a/b', '..\\x', '/abs', '../widget']) {
      expect((await post({ action: 'archive', dir, archived: true })).status).toBe(400)
    }
    fixtureSource()
    fs.symlinkSync('../shared', path.join(root, 'linkdir'))
    expect((await post({ action: 'rename', dir: 'linkdir', name: 'x' })).status).toBe(400)
    expect((await post({ action: 'archive', dir: 'nope', archived: true })).status).toBe(400)
  })

  test('archive: sets and clears archived only; non-boolean is refused before mutation', async () => {
    fixtureSource()
    expect(await post({ action: 'archive', dir: 'widget', archived: true })).toMatchObject({ status: 200 })
    expect(JSON.parse(read('widget/project.json'))).toMatchObject({ archived: true, name: 'Widget One', custom: 42 })
    expect(await post({ action: 'archive', dir: 'widget', archived: false })).toMatchObject({ status: 200 })
    expect(JSON.parse(read('widget/project.json'))).toMatchObject({ archived: false })
    const before = sourceManifestBefore()
    expect((await post({ action: 'archive', dir: 'widget', archived: 'yes' })).status).toBe(400)
    expect(fs.readFileSync(path.join(root, 'widget/project.json'))).toEqual(before)
  })

  test('rename/archive refuse a symlinked project.json and never touch its target', async () => {
    fixtureSource()
    fs.writeFileSync(path.join(tmp, 'outside.json'), '{"name":"out"}')
    fs.rmSync(path.join(root, 'widget/project.json'))
    fs.symlinkSync(path.join(tmp, 'outside.json'), path.join(root, 'widget/project.json'))
    expect((await post({ action: 'rename', dir: 'widget', name: 'x' })).status).toBe(400)
    expect((await post({ action: 'archive', dir: 'widget', archived: true })).status).toBe(400)
    expect(fs.readFileSync(path.join(tmp, 'outside.json'), 'utf8')).toBe('{"name":"out"}')
  })

  test('duplicate: copies own subtree byte-for-byte, skips hidden, rebases manifest, adds wrapper', async () => {
    fixtureSource()
    const srcManifest = sourceManifestBefore()
    const r = await post({ action: 'duplicate', dir: 'widget', name: 'Gadget Two' })
    expect(r.status).toBe(200)
    expect(JSON.parse(r.body)).toEqual({ dir: 'gadget_two' })
    expect(JSON.parse(read('gadget_two/project.json'))).toEqual({ name: 'Gadget Two', description: 'd', archived: false, models: ['.'], lib: ['../shared'], custom: 42 })
    // the canonical entry is wrapped so the new slug stays discoverable under models:["."]
    expect(read('gadget_two/gadget_two.scad')).toContain('include <widget.scad>')
    // byte-identical copies, the self-reference rebased, the shared library untouched
    expect(read('gadget_two/widget.scad')).toBe(read('widget/widget.scad'))
    expect(read('gadget_two/parts/a.scad')).toBe(read('widget/parts/a.scad'))
    expect(read('gadget_two/common/util.scad')).toBe(read('widget/common/util.scad'))
    expect(read('gadget_two/models/deep/b.scad')).toContain('include <../../common/util.scad>')
    expect(read('gadget_two/models/deep/b.scad')).not.toContain('widget/common')
    // root-fallback self-references (file-relative missing, CAD_ROOT hit) re-point into the copy
    expect(read('gadget_two/helper.scad')).toBe(read('widget/helper.scad'))
    expect(read('gadget_two/rootref.scad')).toContain('include <helper.scad>')
    expect(read('gadget_two/rootref2.scad')).toBe('include <helper.scad>\n')
    // comments and string literals that merely contain include syntax are never rewritten
    const rr = read('gadget_two/rootref.scad')
    expect(rr).toContain('// include <widget/helper.scad> stays in a comment')
    expect(rr).toContain('note = "include <widget/helper.scad>";')
    expect(fs.readFileSync(path.join(root, 'gadget_two/bin.dat'))).toEqual(Buffer.from([0, 1, 2, 3, 254, 255]))
    expect(fs.readFileSync(path.join(root, 'gadget_two/img.png'))).toEqual(Buffer.from([137, 80, 78, 71, 1, 2, 3]))
    // hidden trees are skipped; shared sibling libs stay outside the copy
    expect(exists('gadget_two/.hidden')).toBe(false)
    expect(exists('gadget_two/node_modules')).toBe(false)
    expect(exists('gadget_two/shared')).toBe(false)
    // source is untouched, and no staging residue survives
    expect(fs.readFileSync(path.join(root, 'widget/project.json'))).toEqual(srcManifest)
    expect(read('shared/lib.scad')).toBe('module lib() {}\n')
    expect(stagingLeftovers()).toEqual([])
  })

  test('duplicate: multiple root scads and includes survive, with no rewrite of shared refs', async () => {
    fixtureSource()
    fs.writeFileSync(path.join(root, 'widget/extra.scad'), 'include <../shared/lib.scad>\nmodule extra() {}\n')
    expect((await post({ action: 'duplicate', dir: 'widget', name: 'Gadget Two' })).status).toBe(200)
    expect(read('gadget_two/extra.scad')).toBe('include <../shared/lib.scad>\nmodule extra() {}\n') // external dep left alone
    // the second root scad is copied too; canonical entry is still widget.scad
    expect(read('gadget_two/extra.scad')).toBe(read('widget/extra.scad'))
    expect(read('gadget_two/gadget_two.scad')).toContain('include <widget.scad>')
  })

  test('duplicate: rejects symlinks and special entries without creating or touching anything', async () => {
    fixtureSource()
    fs.symlinkSync('../shared/lib.scad', path.join(root, 'widget/link.scad'))
    const srcManifest = sourceManifestBefore()
    const r = await post({ action: 'duplicate', dir: 'widget', name: 'Gadget Two' })
    expect(r.status).toBe(400)
    expect(r.body).toMatch(/symlink|special/)
    expect(exists('gadget_two')).toBe(false)
    expect(stagingLeftovers()).toEqual([])
    expect(fs.readFileSync(path.join(root, 'widget/project.json'))).toEqual(srcManifest)
  })

  test('duplicate: refuses when the wrapper filename already exists in the copy', async () => {
    fixtureSource()
    fs.writeFileSync(path.join(root, 'widget/gadget.scad'), '// unrelated, occupies the canonical name\n')
    const r = await post({ action: 'duplicate', dir: 'widget', name: 'Gadget' })
    expect(r.status).toBe(400)
    expect(r.body).toMatch(/gadget\.scad/)
    expect(exists('gadget')).toBe(false)
    expect(fs.readFileSync(path.join(root, 'widget/gadget.scad'), 'utf8')).toBe('// unrelated, occupies the canonical name\n')
  })

  test('duplicate: duplicating onto its own slug is a collision', async () => {
    fixtureSource()
    const r = await post({ action: 'duplicate', dir: 'widget', name: 'Widget' })
    expect(r.status).toBe(400)
    expect(exists('widget')).toBe(true)
    expect(stagingLeftovers()).toEqual([])
  })

  test('duplicate: invalid name fails before any copy', async () => {
    fixtureSource()
    expect((await post({ action: 'duplicate', dir: 'widget', name: '!!!' })).status).toBe(400)
    expect((await post({ action: 'duplicate', dir: 'widget', name: 'x'.repeat(121) })).status).toBe(400)
    expect(stagingLeftovers()).toEqual([])
  })

  test('duplicate: rejects an unsupported root-relative self-reference whose target was not copied', async () => {
    fixtureSource()
    fs.writeFileSync(path.join(root, 'widget/rootref_hidden.scad'), 'include <widget/.hidden/secret.txt>\n')
    const r = await post({ action: 'duplicate', dir: 'widget', name: 'Gadget Two' })
    expect(r.status).toBe(400)
    expect(r.body).toMatch(/not copied/)
    expect(exists('gadget_two')).toBe(false)
    expect(stagingLeftovers()).toEqual([])
    expect(fs.readFileSync(path.join(root, 'widget/project.json'))).toEqual(sourceManifestBefore())
  })

  test('duplicate: size and file-count bounds fail cleanly with no half-visible project', async () => {
    fixtureSource()
    const attempt = (opts: { maxBytes?: number; maxFiles?: number }) => {
      let err: unknown = null
      try { duplicateProject(root, { action: 'duplicate', dir: 'widget', name: 'Gadget Two' }, opts) } catch (e) { err = e }
      return err
    }
    expect(String((attempt({ maxBytes: 64, maxFiles: 10000 }) as Error).message)).toMatch(/large/)
    expect(String((attempt({ maxBytes: 512 << 20, maxFiles: 3 }) as Error).message)).toMatch(/too many files/)
    expect(exists('gadget_two')).toBe(false)
    expect(stagingLeftovers()).toEqual([])
    expect(fs.readFileSync(path.join(root, 'widget/project.json'))).toEqual(sourceManifestBefore())
  })
})
