// Vite plugin: serves the CAD project folder to the browser, pushes file changes, stores
// LLM API keys, and proxies LLM requests so keys never reach the browser.
//   GET /api/files · GET|PUT|DELETE /api/file?path= (.scad / .stl only; PUT &create=1 won't overwrite)
//   POST /api/mkdir?path= · POST /api/move?from=&to=
//   GET /api/chats · GET|PUT|DELETE /api/chat?id=  (chat history, kept beside the keys)
//   GET /api/keys · PUT /api/keys {provider, key}  (key "" removes it)
//   ANY /llm/<provider>/<path> → <provider base>/<path> with the key added
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { Plugin } from 'vite'
import { PROVIDERS, provider, type KeyStatus } from '../src/agent/providers.ts'

const LOCAL_HOST = /^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/
const SKIP_DIRS = new Set(['node_modules', '.git'])
const FORWARD = ['content-type', 'accept', 'anthropic-version', 'anthropic-beta']

/** Only the editor page may call us: blocks DNS rebinding (Host) and other sites (Origin). */
function allowed(req: IncomingMessage) {
  const host = req.headers.host ?? ''
  const origin = req.headers.origin
  return LOCAL_HOST.test(host) && (!origin || origin === `http://${host}`)
}

async function body(req: IncomingMessage) {
  const chunks: Buffer[] = []
  for await (const c of req) chunks.push(c as Buffer)
  return Buffer.concat(chunks)
}

export function scadFiles(rootDir: string, keyFile: string): Plugin {
  const ROOT = fs.realpathSync(path.resolve(rootDir))
  const inside = (p: string) => p === ROOT || p.startsWith(ROOT + path.sep)
  const rel = (abs: string) => path.relative(ROOT, abs).split(path.sep).join('/')

  // resolve a client path, refusing anything (including symlinks) that leaves ROOT
  const safe = (p: string) => {
    const abs = path.resolve(ROOT, p)
    if (!inside(abs)) throw new Error('path is outside the project')
    let real: string
    try { real = fs.realpathSync(abs) } catch { real = path.join(fs.realpathSync(path.dirname(abs)), path.basename(abs)) }
    if (!inside(real)) throw new Error('path is outside the project')
    return abs
  }

  const list = (dir: string, out = { files: [] as string[], dirs: [] as string[] }) => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (e.name.startsWith('.') || SKIP_DIRS.has(e.name)) continue
      const p = path.join(dir, e.name)
      if (e.isDirectory()) { out.dirs.push(rel(p)); list(p, out) }
      else if (/\.(scad|stl)$/i.test(e.name)) out.files.push(rel(p))
    }
    return out
  }
  const PROJECT_FILE = /\.(scad|stl)$/i
  // names the UI may create: no dot-files, no separators beyond '/', nothing odd
  const validName = (p: string) => p.split('/').every(seg => /^[\w][\w .()+-]*$/.test(seg))

  // Pasted keys live outside anything Vite serves, readable only by this user. Only a missing
  // file means "no keys": a corrupt one is an error, so a save can't silently wipe the others.
  const readKeys = (): Record<string, string> => {
    let text: string
    try { text = fs.readFileSync(keyFile, 'utf8') } catch { return {} }
    const k = JSON.parse(text)
    if (!k || typeof k !== 'object' || Array.isArray(k)) throw new Error(`${keyFile} is not a JSON object`)
    return k
  }
  const writeKeys = (k: Record<string, string>) => {
    fs.mkdirSync(path.dirname(keyFile), { recursive: true, mode: 0o700 })
    const tmp = `${keyFile}.${process.pid}.tmp`
    fs.writeFileSync(tmp, JSON.stringify(k, null, 2), { mode: 0o600 })
    fs.renameSync(tmp, keyFile) // atomic, and the new file is 0600 even if the old one wasn't
  }
  const keyFor = (id: string): [string | undefined, KeyStatus['source']] => {
    const pasted = readKeys()[id]
    if (pasted) return [pasted, 'pasted']
    const env = process.env[provider(id)?.env ?? '']
    return env ? [env, 'env'] : [undefined, null]
  }

  // Chats live per project, outside anything Vite serves. Writes are atomic so a crash can't truncate one.
  const chatDir = path.join(path.dirname(keyFile), 'chats', createHash('sha1').update(ROOT).digest('hex').slice(0, 12))
  const chatFile = (id: string) => {
    if (!/^[\w-]{1,64}$/.test(id)) throw new Error(`invalid chat id: ${id}`)
    return path.join(chatDir, `${id}.json`)
  }
  // the title is near the start of each file, so listing doesn't parse whole chats (renders make them big)
  const chatTitle = (file: string) => {
    const fd = fs.openSync(file, 'r')
    try {
      const head = Buffer.alloc(4096)
      const m = /"title":("(?:[^"\\]|\\.)*")/.exec(head.toString('utf8', 0, fs.readSync(fd, head, 0, head.length, 0)))
      return m ? String(JSON.parse(m[1])) : 'untitled'
    } finally { fs.closeSync(fd) }
  }

  const json = (res: ServerResponse, status: number, data: unknown) => {
    res.statusCode = status
    res.setHeader('content-type', 'application/json')
    res.end(JSON.stringify(data))
  }

  async function proxy(req: IncomingMessage, res: ServerResponse) {
    const url = new URL(req.url ?? '/', 'http://local')
    const [, id, ...rest] = url.pathname.split('/')
    const p = provider(id)
    if (!p) return json(res, 404, { error: { message: `unknown provider ${id}` } })
    const [key] = keyFor(id)
    if (p.needsKey && !key) return json(res, 401, { error: { message: `No API key for ${p.label}. Paste one in the chat panel (Keys).` } })
    // <NAME>_BASE_URL overrides the upstream, as it does for the providers' own SDKs
    const base = (process.env[`${p.env.replace(/_API_KEY$/, '')}_BASE_URL`] ?? p.base).replace(/\/+$/, '')
    const headers: Record<string, string> = {}
    for (const h of FORWARD) { const v = req.headers[h]; if (typeof v === 'string') headers[h] = v }
    if (key) {
      if (p.kind === 'anthropic') headers['x-api-key'] = key
      else headers.authorization = `Bearer ${key}`
    }
    const abort = new AbortController()
    res.on('close', () => { if (!res.writableEnded) abort.abort() })
    let up: Response
    try {
      up = await fetch(`${base}/${rest.join('/')}${url.search}`, {
        method: req.method,
        headers,
        body: req.method === 'GET' || req.method === 'HEAD' ? undefined : await body(req),
        signal: abort.signal,
      })
    } catch (e) {
      if (abort.signal.aborted) return
      return json(res, 502, { error: { message: `${p.label} is unreachable: ${(e as Error).message}` } })
    }
    res.statusCode = up.status
    for (const h of ['content-type', 'request-id', 'x-request-id', 'retry-after']) {
      const v = up.headers.get(h)
      if (v) res.setHeader(h, v)
    }
    if (!up.body) return res.end()
    try { for await (const chunk of up.body) res.write(chunk) } catch { /* client went away */ }
    res.end()
  }

  return {
    name: 'scad-files',
    configureServer(server) {
      server.watcher.add(ROOT)
      const notify = (kind: string) => (file: string) => {
        if (inside(file) && file.endsWith('.scad')) server.ws.send({ type: 'custom', event: 'scad:file', data: { path: rel(file), kind } })
      }
      server.watcher.on('change', notify('change')).on('add', notify('add')).on('unlink', notify('unlink'))
      // anything appearing or disappearing (files, folders, STLs) refreshes the file tree
      const tree = (p: string) => { if (inside(p) && p !== ROOT) server.ws.send({ type: 'custom', event: 'scad:tree', data: {} }) }
      for (const ev of ['add', 'unlink', 'addDir', 'unlinkDir'] as const) server.watcher.on(ev, tree)

      server.middlewares.use('/llm', (req, res) => {
        if (!allowed(req)) { res.statusCode = 403; return res.end('forbidden') }
        proxy(req, res).catch(e => {
          if (res.headersSent) return res.end()
          json(res, 500, { error: { message: (e as Error).message } })
        })
      })

      server.middlewares.use('/api', async (req, res) => {
        if (!allowed(req)) { res.statusCode = 403; return res.end('forbidden') }
        try {
          const url = new URL(req.url ?? '/', 'http://local')
          if (url.pathname === '/files' && req.method === 'GET') {
            const t = list(ROOT)
            return json(res, 200, { root: ROOT, files: t.files.sort(), dirs: t.dirs.sort() })
          }
          if (url.pathname === '/mkdir' && req.method === 'POST') {
            const p = url.searchParams.get('path') ?? ''
            if (!validName(p)) throw new Error(`invalid folder name: ${p}`)
            const abs = safe(p)
            if (fs.existsSync(abs)) throw new Error(`${p} already exists`)
            fs.mkdirSync(abs, { recursive: true })
            return res.end('ok')
          }
          if (url.pathname === '/move' && req.method === 'POST') {
            const from = url.searchParams.get('from') ?? '', to = url.searchParams.get('to') ?? ''
            const a = safe(from), b = safe(to)
            if (a === ROOT) throw new Error('cannot move the project root')
            if (!validName(to)) throw new Error(`invalid name: ${to}`)
            const isDir = fs.statSync(a).isDirectory()
            if (!isDir && !PROJECT_FILE.test(to)) throw new Error('files must stay .scad or .stl')
            if (fs.existsSync(b)) throw new Error(`${to} already exists`)
            if (isDir && (b + path.sep).startsWith(a + path.sep)) throw new Error('cannot move a folder into itself')
            fs.mkdirSync(path.dirname(b), { recursive: true })
            fs.renameSync(a, b)
            return res.end('ok')
          }
          if (url.pathname === '/chats' && req.method === 'GET') {
            let names: string[] = []
            try { names = fs.readdirSync(chatDir).filter(n => n.endsWith('.json')) } catch { /* no chats yet */ }
            const list = names.map(n => {
              const f = path.join(chatDir, n)
              return { id: n.slice(0, -5), title: chatTitle(f), updated: fs.statSync(f).mtimeMs }
            })
            return json(res, 200, list.sort((a, b) => b.updated - a.updated))
          }
          if (url.pathname === '/chat') {
            const f = chatFile(url.searchParams.get('id') ?? '')
            if (req.method === 'GET') {
              res.setHeader('content-type', 'application/json')
              return res.end(fs.readFileSync(f))
            }
            if (req.method === 'DELETE') { fs.rmSync(f, { force: true }); return res.end('ok') }
            if (req.method === 'PUT') {
              const data = await body(req)
              const c = JSON.parse(String(data))
              if (!c || typeof c.title !== 'string' || !Array.isArray(c.messages)) throw new Error('not a chat')
              fs.mkdirSync(chatDir, { recursive: true, mode: 0o700 })
              const tmp = `${f}.${process.pid}.tmp`
              fs.writeFileSync(tmp, data, { mode: 0o600 })
              fs.renameSync(tmp, f)
              return res.end('ok')
            }
          }
          if (url.pathname === '/keys') {
            if (req.method === 'PUT') {
              const { provider: id, key } = JSON.parse(String(await body(req))) as { provider: string; key: string }
              if (!provider(id)) throw new Error(`unknown provider ${id}`)
              const keys = readKeys()
              if (key?.trim()) keys[id] = key.trim()
              else delete keys[id]
              writeKeys(keys)
            }
            const status: KeyStatus[] = PROVIDERS.map(p => {
              const [k, source] = keyFor(p.id)
              return { id: p.id, hasKey: !!k, hint: k ? `…${k.slice(-4)}` : '', source }
            })
            return json(res, 200, status)
          }
          if (url.pathname === '/file') {
            const p = url.searchParams.get('path') ?? ''
            const abs = safe(p)
            if (req.method === 'GET') {
              res.setHeader('content-type', 'text/plain; charset=utf-8')
              return res.end(fs.readFileSync(abs))
            }
            if (req.method === 'DELETE') {
              if (abs === ROOT) throw new Error('cannot delete the project root')
              if (fs.statSync(abs).isDirectory()) {
                if (fs.readdirSync(abs).some(n => n !== '.DS_Store')) throw new Error(`${p} is not empty`)
                fs.rmSync(abs, { recursive: true }) // only a stray .DS_Store can be inside
              } else {
                if (!PROJECT_FILE.test(p)) throw new Error('only .scad and .stl files can be deleted')
                fs.unlinkSync(abs)
              }
              return res.end('ok')
            }
            if (req.method === 'PUT') {
              if (!PROJECT_FILE.test(p)) throw new Error('only .scad and .stl files can be written')
              const exists = fs.existsSync(abs)
              if (exists && url.searchParams.has('create')) throw new Error(`${p} already exists`)
              if (!exists && !validName(p)) throw new Error(`invalid file name: ${p}`) // existing files may keep odd names
              const data = await body(req)
              fs.mkdirSync(path.dirname(abs), { recursive: true })
              fs.writeFileSync(abs, data)
              return res.end('ok')
            }
          }
          res.statusCode = 404
          res.end('not found')
        } catch (e) {
          res.statusCode = 400
          res.end((e as Error).message)
        }
      })
    },
  }
}
