import { createHash } from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { Readable } from 'node:stream'
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'
import { scadFiles } from '../server/plugin'
import { VOICE_AGENT } from '../src/agent/voice-agent'

// Drives the plugin's /api middleware with a stub Vite server, no listening socket.
let tmp: string, root: string, keyFile: string
let api: (req: unknown, res: unknown) => Promise<void>, llm: typeof api
let sent: unknown[], watch: Record<string, ((p: string) => void)[]>

beforeEach(() => {
  tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'scad-plugin-')))
  root = path.join(tmp, 'root')
  fs.mkdirSync(root)
  keyFile = path.join(tmp, 'cfg', 'keys.json')
  const handlers: Record<string, typeof api> = {}
  sent = []
  watch = {}
  const watcher = { add() {}, on(ev: string, h: (p: string) => void) { (watch[ev] ??= []).push(h); return watcher } }
  const server = { watcher, ws: { send: (m: unknown) => sent.push(m) }, middlewares: { use: (p: string, h: typeof api) => { handlers[p] = h } } }
  ;(scadFiles(root, keyFile).configureServer as (s: unknown) => void)(server)
  api = handlers['/api']
  llm = handlers['/llm']
})
afterEach(() => { fs.rmSync(tmp, { recursive: true, force: true }); vi.unstubAllGlobals() })

// resolves once the handler ends the response (the /llm one doesn't return its promise)
async function call(method: string, url: string, data = '', headers: Record<string, string> = {}, handler = api) {
  const req = Object.assign(Readable.from([Buffer.from(data)]), { method, url, headers: { host: 'localhost:5173', ...headers } })
  const out = { status: 200, body: '' }
  let ended = () => {}
  const done = new Promise<void>(r => { ended = r })
  const res = { set statusCode(s: number) { out.status = s }, setHeader() {}, on() {}, write() {}, end(b?: unknown) { out.body = String(b ?? ''); ended() }, headersSent: false }
  await handler(req, res)
  await done
  return out
}

describe('gate', () => {
  test('only the editor page gets in: wrong Host, foreign Origin and cross-site fetches are refused', async () => {
    const refused: Record<string, string>[] = [
      { host: 'evil.example:5173' }, // DNS rebinding
      { origin: 'http://evil.example' }, // another site's fetch or form post
      { origin: 'null' },
      { 'sec-fetch-site': 'cross-site' }, // another site's <img>: no Origin
      { 'sec-fetch-site': 'same-site' }, // another localhost port
    ]
    for (const h of refused) {
      expect(await call('PUT', '/file?path=x.scad', 'x', h)).toEqual({ status: 403, body: 'forbidden' })
      expect(await call('GET', '/openai/models', '', h, llm)).toEqual({ status: 403, body: 'forbidden' })
    }
    expect(fs.existsSync(path.join(root, 'x.scad'))).toBe(false)
    const page = { origin: 'http://localhost:5173', 'sec-fetch-site': 'same-origin' }
    for (const h of [{}, page, { 'sec-fetch-site': 'none' }] as Record<string, string>[]) expect(await call('GET', '/files', '', h)).toMatchObject({ status: 200 })
    expect(await call('PUT', '/file?path=x.scad', 'x', page)).toMatchObject({ status: 200 })
  })
  test('the LLM proxy keeps requests under the provider base', async () => {
    fs.mkdirSync(path.dirname(keyFile), { recursive: true })
    fs.writeFileSync(keyFile, JSON.stringify({ openai: 'sk-test' }))
    const urls: string[] = []
    vi.stubGlobal('fetch', async (url: string) => { urls.push(url); return new Response('{}') })
    for (const p of ['/openai/..%2F..%2Fadmin', '/openai/x/%2e%2e%2F..%2Fadmin', '/openai/..%5Cadmin', '/openai//admin', '/openai/%252e%252e/admin']) {
      expect(await call('GET', p, '', {}, llm)).toMatchObject({ status: 400 })
    }
    expect(await call('GET', '/openai/models?x=1', '', {}, llm)).toMatchObject({ status: 200 })
    expect(urls).toEqual(['https://api.openai.com/v1/models?x=1'])
  })
  test('keys only ever come back masked', async () => {
    fs.mkdirSync(path.dirname(keyFile), { recursive: true })
    fs.writeFileSync(keyFile, JSON.stringify({ openai: 'sk-secret-openai-1234' }))
    const put = await call('PUT', '/keys', JSON.stringify({ provider: 'anthropic', key: 'sk-ant-secret-wxyz' }))
    for (const { body } of [put, await call('GET', '/keys')]) {
      expect(body).not.toContain('secret')
      const hint = (id: string) => JSON.parse(body).find((p: { id: string }) => p.id === id).hint
      expect([hint('openai'), hint('anthropic')]).toEqual(['…1234', '…wxyz'])
    }
  })
})

describe('paths', () => {
  test('creates files and folders under new subfolders', async () => {
    expect(await call('PUT', '/file?path=brackets/l.scad&create=1', 'cube(1);')).toMatchObject({ status: 200 })
    expect(fs.readFileSync(path.join(root, 'brackets/l.scad'), 'utf8')).toBe('cube(1);')
    expect(await call('POST', '/mkdir?path=a/b')).toMatchObject({ status: 200 })
    expect(await call('POST', '/move?from=brackets/l.scad&to=new/deep/l.scad')).toMatchObject({ status: 200 })
    expect(fs.existsSync(path.join(root, 'new/deep/l.scad'))).toBe(true)
  })
  test('refuses a dangling link, so a write cannot land outside the project', async () => {
    fs.mkdirSync(path.join(tmp, 'outside'))
    fs.symlinkSync('../outside/target.scad', path.join(root, 'untitled.scad'))
    fs.symlinkSync('../outside/gone', path.join(root, 'd'))
    expect(await call('PUT', '/file?path=untitled.scad&create=1', 'x')).toEqual({ status: 400, body: 'path is outside the project' })
    expect(await call('PUT', '/file?path=d/x.scad&create=1', 'x')).toMatchObject({ status: 400 })
    expect(fs.readdirSync(path.join(tmp, 'outside'))).toEqual([])
  })
  test('a stale link can be deleted or renamed; its target is never touched', async () => {
    fs.mkdirSync(path.join(tmp, 'outside'))
    fs.writeFileSync(path.join(tmp, 'outside/real.scad'), 'keep')
    fs.symlinkSync('Gone.scad', path.join(root, 'alias.scad'))
    fs.symlinkSync('../outside/real.scad', path.join(root, 'out.scad'))
    expect(await call('POST', '/move?from=alias.scad&to=renamed.scad')).toMatchObject({ status: 200 })
    expect(fs.lstatSync(path.join(root, 'renamed.scad')).isSymbolicLink()).toBe(true)
    expect(await call('DELETE', '/file?path=renamed.scad')).toMatchObject({ status: 200 })
    expect(await call('DELETE', '/file?path=out.scad')).toMatchObject({ status: 200 })
    expect(fs.readdirSync(root)).toEqual([])
    expect(fs.readFileSync(path.join(tmp, 'outside/real.scad'), 'utf8')).toBe('keep')
    expect(await call('DELETE', '/file?path=../outside/real.scad')).toMatchObject({ status: 400 })
  })
  test('case-only rename works, but a different file is never clobbered', async () => {
    fs.writeFileSync(path.join(root, 'Bracket.scad'), 'a')
    fs.writeFileSync(path.join(root, 'other.scad'), 'b')
    expect(await call('POST', '/move?from=Bracket.scad&to=bracket.scad')).toMatchObject({ status: 200 })
    expect(fs.readdirSync(root)).toContain('bracket.scad')
    expect(await call('POST', '/move?from=bracket.scad&to=other.scad')).toEqual({ status: 400, body: 'other.scad already exists' })
    expect(fs.readFileSync(path.join(root, 'other.scad'), 'utf8')).toBe('b')
  })
  test('schematics and SPICE netlists are project files; other types are still refused', async () => {
    expect(await call('PUT', '/file?path=psu.cir&create=1', '* psu')).toMatchObject({ status: 200 })
    expect(await call('PUT', '/file?path=main.kicad_sch&create=1', '(kicad_sch)')).toMatchObject({ status: 200 })
    expect(await call('PUT', '/file?path=psu.cir&create=1', 'x')).toEqual({ status: 400, body: 'psu.cir already exists' })
    expect(await call('GET', '/file?path=psu.cir')).toEqual({ status: 200, body: '* psu' })
    expect(await call('PUT', '/file?path=notes.exe&create=1', 'x')).toEqual({ status: 400, body: 'only .scad, .stl, .kicad_pcb, .kicad_sch, .cir or .sp files can be written' })
    expect(await call('POST', '/move?from=psu.cir&to=sim/psu.sp')).toMatchObject({ status: 200 })
    expect(await call('POST', '/move?from=main.kicad_sch&to=main.txt')).toMatchObject({ status: 400 })
    expect(JSON.parse((await call('GET', '/files')).body)).toMatchObject({ files: ['main.kicad_sch', 'sim/psu.sp'], dirs: ['sim'] })
    fs.writeFileSync(path.join(root, 'notes.txt'), 'keep')
    expect(await call('DELETE', '/file?path=notes.txt')).toMatchObject({ status: 400 })
    expect(await call('DELETE', '/file?path=sim/psu.sp')).toMatchObject({ status: 200 })
    expect(await call('DELETE', '/file?path=main.kicad_sch')).toMatchObject({ status: 200 })
    expect(fs.readdirSync(root).sort()).toEqual(['notes.txt', 'sim'])
  })
  test('read-only assets are listed and readable; never writable, deletable or movable', async () => {
    fs.writeFileSync(path.join(root, 'readme.md'), '# hi')
    fs.writeFileSync(path.join(root, 'notes.txt'), 'plain')
    fs.writeFileSync(path.join(root, 'pic.png'), Buffer.from([137, 80, 78, 71, 1, 2, 3]))
    fs.writeFileSync(path.join(root, 'img.svg'), '<svg/>')
    fs.writeFileSync(path.join(root, 'board.pdf'), '%PDF-1.4\n')
    fs.writeFileSync(path.join(root, 'part.3mf'), '3mf')
    fs.writeFileSync(path.join(root, 'data.csv'), 'id,name')
    fs.writeFileSync(path.join(root, 'design.kicad_pro'), '{"version":1}')
    fs.writeFileSync(path.join(root, 'evil.exe'), 'x')
    fs.writeFileSync(path.join(root, 'page.html'), '<html>')
    fs.writeFileSync(path.join(root, 'config.json'), '{}')
    const files = JSON.parse((await call('GET', '/files')).body).files
    expect(files).toEqual(['board.pdf', 'data.csv', 'design.kicad_pro', 'img.svg', 'notes.txt', 'part.3mf', 'pic.png', 'readme.md'])
    const body = (await call('GET', '/file?path=pic.png')).body
    expect(body).toContain('PNG')
    expect(await call('GET', '/file?path=readme.md')).toMatchObject({ status: 200, body: '# hi' })
    expect(await call('GET', '/file?path=data.csv')).toMatchObject({ status: 200 })
    expect(await call('GET', '/file?path=design.kicad_pro')).toMatchObject({ status: 200 })
    expect(await call('PUT', '/file?path=pic.png&create=1', 'y')).toMatchObject({ status: 400 })
    expect(await call('PUT', '/file?path=readme.md&create=1', 'y')).toMatchObject({ status: 400 })
    expect(await call('PUT', '/file?path=notes.txt&create=1', 'y')).toMatchObject({ status: 400 })
    expect(await call('DELETE', '/file?path=pic.png')).toMatchObject({ status: 400 })
    expect(await call('DELETE', '/file?path=readme.md')).toMatchObject({ status: 400 })
    expect(await call('POST', '/move?from=pic.png&to=p.png')).toMatchObject({ status: 400 })
    expect(await call('POST', '/move?from=readme.md&to=copy.md')).toMatchObject({ status: 400 })
    expect(await call('GET', '/file?path=evil.exe')).toEqual({ status: 400, body: 'not a project file' })
    expect(await call('GET', '/file?path=page.html')).toEqual({ status: 400, body: 'not a project file' })
    expect(await call('GET', '/file?path=config.json')).toEqual({ status: 400, body: 'not a project file' })
  })
  test('asset changes reach the page; exports (STL) only refresh the tree', () => {
    for (const f of ['readme.md', 'notes.txt', 'pic.png', 'img.svg', 'board.pdf', 'part.3mf', 'data.csv', 'design.kicad_pro', 'a.stl']) for (const h of watch.change) h(path.join(root, f))
    expect(sent).toEqual([
      'readme.md', 'notes.txt', 'pic.png', 'img.svg', 'board.pdf', 'part.3mf', 'data.csv', 'design.kicad_pro',
    ].map(p => ({ type: 'custom', event: 'scad:file', data: { path: p, kind: 'change' } })))
  })
  test('project.json and part.json are listed, written and watched like models; other JSON is not', async () => {
    expect(await call('PUT', '/file?path=chair/project.json&create=1', '{}')).toMatchObject({ status: 200 })
    expect(await call('PUT', '/file?path=chair/seat/part.json&create=1', '{"parts": []}')).toMatchObject({ status: 200 })
    expect(await call('PUT', '/file?path=package.json&create=1', '{}')).toMatchObject({ status: 400 })
    fs.writeFileSync(path.join(root, 'chair/notes.json'), '{}')
    expect(JSON.parse((await call('GET', '/files')).body).files).toEqual(['chair/project.json', 'chair/seat/part.json'])
    expect(await call('GET', '/file?path=chair/seat/part.json')).toEqual({ status: 200, body: '{"parts": []}' })
    for (const h of watch.change) { h(path.join(root, 'chair/project.json')); h(path.join(root, 'chair/notes.json')) }
    expect(sent).toEqual([{ type: 'custom', event: 'scad:file', data: { path: 'chair/project.json', kind: 'change' } }])
  })
  test("KiCad's _autosave- copies aren't listed", async () => {
    fs.writeFileSync(path.join(root, 'board.kicad_pcb'), '(kicad_pcb)')
    fs.writeFileSync(path.join(root, '_autosave-board.kicad_pcb'), '(kicad_pcb)')
    expect(JSON.parse((await call('GET', '/files')).body).files).toEqual(['board.kicad_pcb'])
    fs.rmSync(path.join(root, 'board.kicad_pcb')); fs.rmSync(path.join(root, '_autosave-board.kicad_pcb'))
  })
  test('model, board, schematic and netlist changes reach the page; exports only refresh the tree', () => {
    for (const f of ['a.scad', 'b.kicad_pcb', 'b.kicad_sch', 'psu.cir', 'sim/PSU.SP', 'a.stl']) for (const h of watch.change) h(path.join(root, f))
    const files = ['a.scad', 'b.kicad_pcb', 'b.kicad_sch', 'psu.cir', 'sim/PSU.SP']
    expect(sent).toEqual(files.map(p => ({ type: 'custom', event: 'scad:file', data: { path: p, kind: 'change' } })))
  })
  test('a link renamed onto its own target never replaces the file', async () => {
    fs.writeFileSync(path.join(root, 'Bracket.scad'), 'a')
    fs.symlinkSync('Bracket.scad', path.join(root, 'alias.scad'))
    expect(await call('POST', '/move?from=alias.scad&to=Bracket.scad')).toEqual({ status: 400, body: 'Bracket.scad already exists' })
    expect(fs.readFileSync(path.join(root, 'Bracket.scad'), 'utf8')).toBe('a')
  })
})

test('voice session recreates an agent that vanished with the config unchanged', async () => {
  fs.mkdirSync(path.dirname(keyFile), { recursive: true })
  fs.writeFileSync(keyFile, JSON.stringify({ elevenlabs: 'k' }))
  const voiceFile = path.join(path.dirname(keyFile), 'voice.json')
  const hash = createHash('sha1').update(JSON.stringify(VOICE_AGENT)).digest('hex')
  fs.writeFileSync(voiceFile, JSON.stringify({ agent_id: 'old', hash }))
  vi.stubGlobal('fetch', async (url: string) => {
    const r = (status: number, b: unknown) => new Response(JSON.stringify(b), { status })
    if (url.includes('/agents/create')) return r(200, { agent_id: 'new' })
    if (url.includes('agent_id=new')) return r(200, { signed_url: 'wss://ok' })
    return r(404, { detail: 'agent not found' })
  })
  expect(await call('POST', '/voice/session')).toEqual({ status: 200, body: JSON.stringify({ signed_url: 'wss://ok' }) })
  expect(JSON.parse(fs.readFileSync(voiceFile, 'utf8')).agent_id).toBe('new')
})
