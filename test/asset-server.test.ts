import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { afterAll, beforeAll, describe, expect, test } from 'vitest'
import { createServer, type ViteDevServer } from 'vite'
import { scadFiles } from '../server/plugin'

// Real integration: a genuine Vite dev server with the plugin wired to a scratch fixture
// root, exercised over HTTP (not through a stub). Mirrors the shared Node/Rust/Go asset
// contract: listing, real MIME, nosniff, download disposition, and read-only enforcement.
let tmp: string, root: string, keyFile: string
let server: ViteDevServer
let base: string

const PNG = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13])
const JPEG = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46])
const GIF = Buffer.from('GIF89a')
const WEBP = Buffer.from('RIFF\x00\x00\x00\x00WEBPVP8 ')

beforeAll(async () => {
  tmp = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'scad-assets-')))
  root = path.join(tmp, 'root')
  fs.mkdirSync(root)
  keyFile = path.join(tmp, 'cfg', 'keys.json')
  fs.mkdirSync(path.join(root, 'docs'))

  fs.writeFileSync(path.join(root, 'README.md'), '# hi\n')
  fs.writeFileSync(path.join(root, 'notes.txt'), 'plain text')
  fs.writeFileSync(path.join(root, 'data.csv'), 'id,name\n1,x')
  fs.writeFileSync(path.join(root, 'photo.png'), PNG)
  fs.writeFileSync(path.join(root, 'photo.jpg'), JPEG)
  fs.writeFileSync(path.join(root, 'photo.jpeg'), JPEG)
  fs.writeFileSync(path.join(root, 'anim.gif'), GIF)
  fs.writeFileSync(path.join(root, 'img.webp'), WEBP)
  fs.writeFileSync(path.join(root, 'design.svg'), '<svg xmlns="http://www.w3.org/2000/svg"/>')
  fs.writeFileSync(path.join(root, 'design.kicad_pro'), '{"version":1,"board":{"design_settings":{}}}')
  fs.writeFileSync(path.join(root, 'board.pdf'), '%PDF-1.4\n1 0 obj\nendobj\n')
  fs.writeFileSync(path.join(root, 'part.3mf'), '3mf zip bytes')
  fs.writeFileSync(path.join(root, 'docs/readme.md'), '# docs\n')
  fs.writeFileSync(path.join(root, 'model.scad'), 'cube(1);\n')

  fs.writeFileSync(path.join(root, 'evil.exe'), 'MZ')
  fs.writeFileSync(path.join(root, 'page.html'), '<html><script>alert(1)</script></html>')
  fs.writeFileSync(path.join(root, 'script.js'), 'alert(1)')
  fs.writeFileSync(path.join(root, 'config.json'), '{"x":1}')
  fs.writeFileSync(path.join(root, 'notes.bak'), 'x')

  // symlinks: one escaping the project (must be refused), one inside it (allowed)
  fs.writeFileSync(path.join(tmp, 'outside.md'), 'outside')
  fs.symlinkSync('../outside.md', path.join(root, 'escape.md'))
  fs.symlinkSync('README.md', path.join(root, 'inside.md'))

  server = await createServer({
    root,
    configFile: false,
    logLevel: 'silent',
    appType: 'custom',
    server: { host: '127.0.0.1', port: 0, strictPort: false, cors: false },
    plugins: [scadFiles(root, keyFile)],
  })
  await server.listen()
  const addr = server.httpServer!.address()
  const port = typeof addr === 'object' && addr ? addr.port : 0
  base = `http://127.0.0.1:${port}`
})

afterAll(async () => {
  await server.close()
  fs.rmSync(tmp, { recursive: true, force: true })
})

const get = async (p: string) => {
  const r = await fetch(`${base}${p}`)
  return { status: r.status, headers: r.headers, buf: Buffer.from(await r.arrayBuffer()) }
}

describe('asset server (real HTTP)', () => {
  test('GET /api/files lists every allowlisted asset (recursively), readOnly:false, nothing else', async () => {
    const r = await fetch(`${base}/api/files`)
    expect(r.status).toBe(200)
    const b = await r.json()
    expect(b.readOnly).toBe(false)
    expect(b.files).toEqual([
      'README.md', 'anim.gif', 'board.pdf', 'data.csv', 'design.kicad_pro', 'design.svg', 'docs/readme.md',
      'escape.md', 'img.webp', 'inside.md', 'model.scad', 'notes.txt', 'part.3mf', 'photo.jpeg', 'photo.jpg', 'photo.png',
    ])
    expect(b.dirs).toEqual(['docs'])
    for (const bad of ['evil.exe', 'page.html', 'script.js', 'config.json', 'notes.bak']) {
      expect(b.files).not.toContain(bad)
    }
  })

  test('GET serves exact bytes with real MIME and nosniff; SVG/PDF/3MF force a download', async () => {
    const cases: [string, string, string | null, Buffer][] = [
      ['README.md', 'text/plain; charset=utf-8', null, Buffer.from('# hi\n')],
      ['notes.txt', 'text/plain; charset=utf-8', null, Buffer.from('plain text')],
      ['data.csv', 'text/plain; charset=utf-8', null, Buffer.from('id,name\n1,x')],
      ['docs/readme.md', 'text/plain; charset=utf-8', null, Buffer.from('# docs\n')],
      ['design.svg', 'text/plain; charset=utf-8', 'attachment', Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"/>')],
      ['design.kicad_pro', 'text/plain; charset=utf-8', null, Buffer.from('{"version":1,"board":{"design_settings":{}}}')],
      ['photo.png', 'image/png', null, PNG],
      ['photo.jpg', 'image/jpeg', null, JPEG],
      ['photo.jpeg', 'image/jpeg', null, JPEG],
      ['anim.gif', 'image/gif', null, GIF],
      ['img.webp', 'image/webp', null, WEBP],
      ['board.pdf', 'application/octet-stream', 'attachment', Buffer.from('%PDF-1.4\n1 0 obj\nendobj\n')],
      ['part.3mf', 'application/octet-stream', 'attachment', Buffer.from('3mf zip bytes')],
    ]
    for (const [p, type, disp, bytes] of cases) {
      const r = await get(`/api/file?path=${encodeURIComponent(p)}`)
      expect(r.status).toBe(200)
      expect(r.headers.get('content-type')).toBe(type)
      expect(r.headers.get('x-content-type-options')).toBe('nosniff')
      if (disp) expect(r.headers.get('content-disposition')).toBe(disp)
      else expect(r.headers.get('content-disposition')).toBeNull()
      expect(r.buf.equals(bytes)).toBe(true)
    }
  })

  test('assets are never writable, deletable or movable', async () => {
    for (const p of ['photo.png', 'README.md', 'design.svg', 'board.pdf']) {
      const put = await fetch(`${base}/api/file?path=${encodeURIComponent(p)}&create=1`, { method: 'PUT', body: 'x' })
      expect(put.status).toBe(400)
      expect(await put.text()).toMatch(/only .* files can be written/)
      const del = await fetch(`${base}/api/file?path=${encodeURIComponent(p)}`, { method: 'DELETE' })
      expect(del.status).toBe(400)
      expect(await del.text()).toMatch(/only .* files can be deleted/)
      const mv = await fetch(`${base}/api/move?from=${encodeURIComponent(p)}&to=${encodeURIComponent('copy' + path.extname(p))}`, { method: 'POST' })
      expect(mv.status).toBe(400)
      expect(await mv.text()).toMatch(/files must stay/)
    }
    // the source file survives all of it
    expect((await get('/api/file?path=photo.png')).buf.equals(PNG)).toBe(true)
    expect(fs.readFileSync(path.join(root, 'photo.png')).equals(PNG)).toBe(true)
  })

  test('no HTML/JS/arbitrary JSON/executables: non-allowlisted types are refused', async () => {
    for (const p of ['evil.exe', 'page.html', 'script.js', 'config.json', 'notes.bak', 'x.py', 'y.zip']) {
      const r = await get(`/api/file?path=${encodeURIComponent(p)}`)
      expect(r.status).toBe(400)
      expect(r.buf.toString()).toBe('not a project file')
    }
    expect((await get('/api/file?path=')).status).toBe(400)
  })

  test('Host/Origin/path safety is unchanged: wrong Host is forbidden, traversal and escaping symlinks are refused', async () => {
    const evil = await new Promise<{ status: number }>(resolve => {
      const req = http.request(base, { method: 'GET', path: '/api/files', headers: { host: 'evil.example:9999' } }, res => {
        res.resume()
        res.on('end', () => resolve({ status: res.statusCode ?? 0 }))
      })
      req.end()
    })
    expect(evil.status).toBe(403)

    for (const p of ['../outside.md', 'docs/../../outside.md']) {
      const r = await get(`/api/file?path=${encodeURIComponent(p)}`)
      expect(r.status).toBe(400)
      expect(r.buf.toString()).toMatch(/outside the project/)
    }
    // an absolute path without an allowed extension is rejected by the allowlist
    expect((await get('/api/file?path=%2Fetc%2Fpasswd')).status).toBe(400)
    // a pre-encoded %2F is a literal (nonexistent) filename, still refused
    expect((await get('/api/file?path=%2E%2E%252Foutside.md')).status).toBe(400)
    // a symlink escaping the project is refused; one staying inside is served
    expect((await get('/api/file?path=escape.md')).status).toBe(400)
    expect((await get('/api/file?path=inside.md')).status).toBe(200)
  })

  test('real watcher emits scad:file for asset changes, never for exports', async () => {
    const sent: unknown[] = []
    const orig = server.ws.send.bind(server.ws)
    server.ws.send = ((m: unknown) => { sent.push(m); return orig(m as never) }) as typeof server.ws.send
    try {
      for (const f of ['README.md', 'photo.png', 'design.svg', 'board.pdf', 'data.csv', 'chair.stl']) {
        server.watcher.emit('change', path.join(root, f))
      }
      expect(sent).toEqual([
        'README.md', 'photo.png', 'design.svg', 'board.pdf', 'data.csv',
      ].map(p => ({ type: 'custom', event: 'scad:file', data: { path: p, kind: 'change' } })))
    } finally {
      server.ws.send = orig
    }
  })
})
