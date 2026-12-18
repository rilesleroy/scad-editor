// Vite plugin: serves the CAD project folder to the browser, pushes file changes, stores
// LLM API keys, and proxies LLM requests so keys never reach the browser.
//   GET /api/files (readOnly:false) · GET|PUT|DELETE /api/file?path= (project files are writable;
//   GET also serves read-only assets — .md/.txt/.png/.jpg/.jpeg/.gif/.webp/.svg/.kicad_pro/.3mf/.pdf/.csv
//   — with real MIME; PUT &create=1 won't overwrite)
//   POST /api/mkdir?path= · POST /api/move?from=&to= · POST /api/project (create/rename/duplicate/archive)
//   GET /api/chats · GET|PUT|DELETE /api/chat?id=  (chat history, kept beside the keys)
//   POST /api/voice/session {settings} → { signed_url }  (ElevenLabs brainstorm agent, created on first use)
//   GET /api/voice/voices → [{ id, name, category, preview, labels }]
//   GET /api/keys · PUT /api/keys {provider, key}  (key "" removes it)
//   ANY /llm/<provider>/<path> → <provider base>/<path> with the key added
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { Plugin } from 'vite'
import { KEYED, VOICE, provider, type KeyStatus } from '../src/agent/providers.ts'
import { applyVoiceSettings } from '../src/agent/voice-agent.ts'
import { handleProject } from './projects'

const LOCAL_HOST = /^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/
/** Extra Host names this server answers to, comma separated, as in server-rs (ALLOWED_HOSTS). */
const ALLOWED_HOSTS = (process.env.ALLOWED_HOSTS ?? '').split(',').map(h => h.trim()).filter(Boolean)
const MAX_BODY = 64 << 20 // the same cap as server-rs (axum DefaultBodyLimit)
const CHAT_HEAD = 4096 // a chat's title sits near its start; listing must not read whole files
const TITLE_FIELD = '"title":'
const SKIP_DIRS = new Set(['node_modules', '.git'])
const FORWARD = ['content-type', 'accept', 'anthropic-version', 'anthropic-beta']

/** Only the editor page may call us: blocks DNS rebinding (Host) and other sites (Origin, and
 *  Sec-Fetch-Site for the no-cors GETs an <img> or <script> sends without an Origin). Accepts
 *  http and https origins, and the same extra Host names as server-rs (ALLOWED_HOSTS). */
function allowed(req: IncomingMessage) {
  const host = req.headers.host ?? ''
  const name = host.replace(/:\d+$/, '')
  const local = LOCAL_HOST.test(host) || ALLOWED_HOSTS.some(h => h === name || h === host)
  const origin = req.headers.origin
  const site = req.headers['sec-fetch-site'] // absent from curl and older browsers; "none" is the address bar
  return local && (!origin || origin === `http://${host}` || origin === `https://${host}`) && (site === undefined || site === 'same-origin' || site === 'none')
}

/** The upstream path must stay under the provider's base (same rule as server-rs): no empty first
 *  segment and no '.' or '..' segment in any spelling a URL parser or the upstream may resolve. */
function underBase(p: string) {
  let s: string
  try { s = decodeURIComponent(p) } catch { return false } // decoded once, as axum hands it to server-rs
  s = s.toLowerCase().replace(/%2e/g, '.').replace(/%2f/g, '/').replace(/%5c/g, '\\')
  return !/^[/\\]/.test(s) && !s.split(/[/\\]/).some(seg => seg === '.' || seg === '..')
}

/** A handler failure carrying its HTTP status; every other error is a 400, as in server-rs. */
class HttpError extends Error {
  constructor(readonly status: number, message: string) { super(message) }
}

/** The request body, refusing anything over 64 MiB. The request is paused rather than destroyed,
 *  so the 413 can still reach a client that is uploading. */
function body(req: IncomingMessage): Promise<Buffer<ArrayBuffer>> {
  return new Promise<Buffer<ArrayBuffer>>((resolve, reject) => {
    const chunks: Buffer[] = []
    let n = 0
    req.on('data', (c: Buffer) => {
      n += c.length
      if (n > MAX_BODY) { req.pause(); reject(new HttpError(413, `request body over ${MAX_BODY >> 20} MiB`)); return }
      chunks.push(c)
    })
    req.on('end', () => resolve(Buffer.concat(chunks)))
    req.on('error', reject)
  })
}

export function scadFiles(rootDir: string, keyFile: string): Plugin {
  const ROOT = fs.realpathSync(path.resolve(rootDir))
  const inside = (p: string) => p === ROOT || p.startsWith(ROOT + path.sep)
  const rel = (abs: string) => path.relative(ROOT, abs).split(path.sep).join('/')

  /** Rename without replacing: rename(2) silently replaces a destination created after the lstat
   *  check. Reserve the name with an exclusive create first — the kernel returns EEXIST, not a
   *  check-then-act — then rename over our own placeholder, which loses nothing. */
  const renameNoReplace = (a: string, b: string) => {
    const isDir = fs.lstatSync(a).isDirectory()
    if (isDir) fs.mkdirSync(b)
    else fs.closeSync(fs.openSync(b, 'wx', 0o600))
    try { fs.renameSync(a, b) }
    catch (e) {
      try { isDir ? fs.rmdirSync(b) : fs.unlinkSync(b) } catch { /* already gone */ }
      throw e
    }
  }

  // resolve a client path, refusing anything (including symlinks) that leaves ROOT
  const safe = (p: string) => {
    const abs = path.resolve(ROOT, p)
    if (!inside(abs)) throw new Error('path is outside the project')
    // check the nearest entry that exists, so new subfolders work; lstat so a dangling link counts
    let a = abs
    while (!fs.lstatSync(a, { throwIfNoEntry: false })) a = path.dirname(a)
    let real: string
    try { real = fs.realpathSync(a) } catch { throw new Error('path is outside the project') } // dangling link
    if (!inside(real)) throw new Error('path is outside the project')
    return abs
  }

  // an entry to remove or rename: only its folder is resolved, never the entry itself, so a stale
  // (dangling) link inside the project can be cleaned up; removing or moving a link never touches its target
  const safeEntry = (p: string) => {
    const abs = path.resolve(ROOT, p)
    if (!inside(abs) || abs === ROOT) throw new Error('path is outside the project')
    safe(path.relative(ROOT, path.dirname(abs)) || '.')
    return abs
  }

  const list = (dir: string, out = { files: [] as string[], dirs: [] as string[] }) => {
    // one unreadable folder (permissions, a vanished directory) must not fail the whole tree
    const entries = (() => { try { return fs.readdirSync(dir, { withFileTypes: true }) } catch { return [] } })()
    for (const e of entries) {
      if (e.name.startsWith('.') || SKIP_DIRS.has(e.name)) continue
      const p = path.join(dir, e.name)
      const r = rel(p)
      if (e.isDirectory()) { out.dirs.push(r); list(p, out) }
      else if (projectFile(r) || isAsset(r)) out.files.push(r)
    }
    return out
  }
  // models, their exports, the KiCad boards/schematics they're built around, and SPICE netlists
  // (not KiCad's _autosave-<name> copies, which would show up as a second board or schematic)
  const PROJECT_FILE = /^(?!.*(?:^|[/\\])_autosave-[^/\\]*$).*\.(scad|stl|kicad_pcb|kicad_sch|cir|sp)$/i
  // everything but exports: an open page re-reads these when they change on disk (assets included)
  const LIVE_FILE = /^(?!.*(?:^|[/\\])_autosave-[^/\\]*$).*\.(scad|kicad_pcb|kicad_sch|cir|sp|md|txt|png|jpg|jpeg|gif|webp|svg|kicad_pro|3mf|pdf|csv)$/i
  // optional project / part manifests (src/ui/manifest.ts): listed, written and watched like models
  const MANIFEST = /(?:^|[/\\])(?:project|part)\.json$/
  const PREFS = /^prefs[.]json$/
  // one relative-path predicate for listing, reading, writing, deleting, moving and watching (as site/main.go)
  const projectFile = (p: string) => PROJECT_FILE.test(p) || MANIFEST.test(p) || PREFS.test(p)
  // Read-only support assets: listed, readable and watched, but never writable / deletable / movable.
  const ASSET_FILE = /\.(md|txt|png|jpg|jpeg|gif|webp|svg|kicad_pro|3mf|pdf|csv)$/i
  const isAsset = (p: string) => ASSET_FILE.test(p)
  // what GET /api/file may serve: everything it may write, plus the read-only assets
  const readable = (p: string) => projectFile(p) || isAsset(p)
  const TYPES = '.scad, .stl, .kicad_pcb, .kicad_sch, .cir or .sp'
  // MIME for a served file: project code stays plain text; assets get their real type — SVG is
  // flat text (never executed) and, with PDF/3MF, is downloaded rather than rendered inline.
  const serveAs = (p: string): { type: string; download: boolean } => {
    switch (path.extname(p).toLowerCase()) {
      case '.png': return { type: 'image/png', download: false }
      case '.jpg': case '.jpeg': return { type: 'image/jpeg', download: false }
      case '.gif': return { type: 'image/gif', download: false }
      case '.webp': return { type: 'image/webp', download: false }
      case '.3mf': case '.pdf': return { type: 'application/octet-stream', download: true }
      case '.svg': return { type: 'text/plain; charset=utf-8', download: true }
      default: return { type: 'text/plain; charset=utf-8', download: false }
    }
  }
  // names the UI may create: no dot-files, no separators beyond '/', nothing odd
  const validName = (p: string) => p.split('/').every(seg => /^[\w][\w .()+-]*$/.test(seg))

  // Pasted keys live outside anything Vite serves, readable only by this user. Only a missing
  // file means "no keys": a corrupt one is an error, so a save can't silently wipe the others.
  const readKeys = (): Record<string, string> => {
    let text: string
    try { text = fs.readFileSync(keyFile, 'utf8') }
    catch (e) {
      if ((e as NodeJS.ErrnoException).code === 'ENOENT') return {} // first save: no file yet
      throw e // unreadable for any other reason (permissions, a directory): never overwrite the keys
    }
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
  const chatTitle = (file: string): string => {
    // like server-rs: only the head is read, since a chat's renders make it big
    let head: string
    try {
      const fd = fs.openSync(file, 'r')
      try {
        const buf = Buffer.alloc(CHAT_HEAD)
        head = buf.toString('utf8', 0, fs.readSync(fd, buf, 0, CHAT_HEAD, 0))
      } finally { fs.closeSync(fd) }
    } catch { return 'untitled' }
    const i = head.indexOf(TITLE_FIELD)
    if (i < 0) return 'untitled'
    const m = /^\s*("(?:[^"\\]|\\.)*")/.exec(head.slice(i + TITLE_FIELD.length))
    if (!m) return 'untitled'
    try {
      const t: unknown = JSON.parse(m[1])
      return typeof t === 'string' ? t : 'untitled'
    } catch { return 'untitled' }
  }

  // The voice agent's id, and a hash of the config it was last given, beside the keys.
  const voiceFile = path.join(path.dirname(keyFile), 'voice.json')
  const elevenlabs = () => {
    const [key] = keyFor(VOICE.id)
    if (!key) throw new Error('No ElevenLabs API key. Paste one under 🔑 API keys.')
    const base = (process.env.ELEVENLABS_BASE_URL ?? VOICE.base).replace(/\/+$/, '')
    return async (method: string, p: string, body?: unknown) => {
      const r = await fetch(`${base}${p}`, { method, headers: { 'xi-api-key': key, 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) })
      const text = await r.text()
      if (!r.ok) throw Object.assign(new Error(`ElevenLabs ${r.status}: ${text.slice(0, 300)}`), { status: r.status })
      return JSON.parse(text)
    }
  }

  async function voiceVoices() {
    const r = await elevenlabs()('GET', '/v2/voices?page_size=100&include_total_count=false&sort=name&sort_direction=asc')
    return (r.voices ?? []).map((v: Record<string, unknown>) => ({ id: v.voice_id, name: v.name, category: v.category, preview: v.preview_url, labels: v.labels }))
  }

  async function voiceSession(settings: unknown): Promise<{ signed_url: string }> {
    const agent = applyVoiceSettings(settings) // the Voice area's choices over voice-agent.json
    const call = elevenlabs()
    const hash = createHash('sha1').update(JSON.stringify(agent)).digest('hex')
    let saved: { agent_id?: string; hash?: string } = {}
    try { saved = JSON.parse(fs.readFileSync(voiceFile, 'utf8')) } catch { /* first use */ }
    const save = (agent_id: string) => {
      fs.mkdirSync(path.dirname(voiceFile), { recursive: true, mode: 0o700 })
      const tmp = `${voiceFile}.${process.pid}.tmp`
      fs.writeFileSync(tmp, JSON.stringify({ agent_id, hash }), { mode: 0o600 })
      fs.renameSync(tmp, voiceFile)
    }
    if (saved.agent_id && saved.hash !== hash) {
      try { await call('PATCH', `/v1/convai/agents/${saved.agent_id}`, agent); save(saved.agent_id) }
      catch (e) { if ((e as { status?: number }).status === 404) saved = {}; else throw e } // deleted in the dashboard
    }
    const create = async () => {
      const id = (await call('POST', '/v1/convai/agents/create', agent)).agent_id as string
      save(id)
      return id
    }
    const signed = (id: string) => call('GET', `/v1/convai/conversation/get-signed-url?agent_id=${encodeURIComponent(id)}`)
    if (!saved.agent_id) saved.agent_id = await create()
    // the agent can vanish with the config unchanged (deleted in the dashboard, key for another account)
    try { return await signed(saved.agent_id) }
    catch (e) { if ((e as { status?: number }).status !== 404) throw e }
    return signed(await create())
  }

  const json = (res: ServerResponse, status: number, data: unknown) => {
    res.statusCode = status
    res.setHeader('content-type', 'application/json')
    res.end(JSON.stringify(data))
  }

  async function proxy(req: IncomingMessage, res: ServerResponse) {
    const url = new URL(req.url ?? '/', 'http://local')
    const [, id, ...rest] = url.pathname.split('/')
    const sub = rest.join('/')
    if (!underBase(sub)) return json(res, 400, { error: { message: `invalid provider path ${sub}` } })
    const p = provider(id)
    if (!p || p.kind === 'voice') return json(res, 404, { error: { message: `unknown provider ${id}` } })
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
      up = await fetch(`${base}/${sub}${url.search}`, {
        method: req.method,
        headers,
        body: req.method === 'GET' || req.method === 'HEAD' ? undefined : await body(req),
        signal: abort.signal,
        redirect: 'manual', // never follow a provider redirect: the key must not travel to wherever it points
      })
    } catch (e) {
      if (abort.signal.aborted) return
      return json(res, 502, { error: { message: `${p.label} is unreachable: ${(e as Error).message}` } })
    }
    res.statusCode = up.status
    for (const h of ['content-type', 'location', 'request-id', 'x-request-id', 'retry-after']) {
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
        if (!inside(file)) return
        const r = rel(file) // the predicates are relative-path rules, like list/write/delete/move
        if (LIVE_FILE.test(r) || MANIFEST.test(r) || PREFS.test(r)) server.ws.send({ type: 'custom', event: 'scad:file', data: { path: r, kind } })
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
            return json(res, 200, { root: ROOT, files: t.files.sort(), dirs: t.dirs.sort(), readOnly: false })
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
            if (path.resolve(ROOT, from) === ROOT) throw new Error('cannot move the project root')
            const a = safeEntry(from), b = safe(to)
            if (!validName(to)) throw new Error(`invalid name: ${to}`)
            const isDir = fs.lstatSync(a).isDirectory()
            if (!isDir && !projectFile(to)) throw new Error(`files must stay ${TYPES}`)
            // the same entry under another case is a case-only rename on a case-insensitive disk;
            // lstat, so a link renamed onto its own target can't replace the file with the link
            const lb = fs.lstatSync(b, { throwIfNoEntry: false })
            if (lb) {
              const la = fs.lstatSync(a)
              if (la.ino !== lb.ino || la.dev !== lb.dev || a.toLowerCase() !== b.toLowerCase()) throw new Error(`${to} already exists`)
            }
            if (isDir && (b + path.sep).startsWith(a + path.sep)) throw new Error('cannot move a folder into itself')
            fs.mkdirSync(path.dirname(b), { recursive: true })
            try {
              if (lb) fs.renameSync(a, b) // the same entry under another case: a case-only rename
              else renameNoReplace(a, b)
            } catch (e) {
              const code = (e as NodeJS.ErrnoException).code
              if (code === 'EEXIST' || code === 'ENOTEMPTY' || code === 'EISDIR') throw new Error(`${to} already exists`)
              throw e
            }
            return res.end('ok')
          }
          if (url.pathname === '/project' && req.method === 'POST') {
            const data = JSON.parse(String(await body(req)))
            return json(res, 200, handleProject(ROOT, data))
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
          if (url.pathname === '/voice/voices' && req.method === 'GET') {
            try { return json(res, 200, await voiceVoices()) }
            catch (e) { return json(res, 502, { error: { message: (e as Error).message } }) }
          }
          if (url.pathname === '/voice/session' && req.method === 'POST') {
            const raw = String(await body(req))
            try { return json(res, 200, await voiceSession(raw ? JSON.parse(raw) : {})) }
            catch (e) { return json(res, 502, { error: { message: (e as Error).message } }) }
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
            const status: KeyStatus[] = KEYED.map(p => {
              const [k, source] = keyFor(p.id)
              return { id: p.id, hasKey: !!k, hint: k ? `…${k.slice(-4)}` : '', source }
            })
            return json(res, 200, status)
          }
          if (url.pathname === '/file') {
            const p = url.searchParams.get('path') ?? ''
            if (req.method === 'GET') {
              if (!readable(p)) throw new HttpError(400, 'not a project file')
              const { type, download } = serveAs(p)
              res.setHeader('content-type', type)
              res.setHeader('x-content-type-options', 'nosniff')
              if (download) res.setHeader('content-disposition', 'attachment')
              return res.end(fs.readFileSync(safe(p)))
            }
            const abs = req.method === 'DELETE' ? '' : safe(p) // delete checks the entry itself (safeEntry)
            if (req.method === 'DELETE') {
              if (path.resolve(ROOT, p) === ROOT) throw new Error('cannot delete the project root')
              const entry = safeEntry(p)
              if (fs.lstatSync(entry).isDirectory()) {
                if (fs.readdirSync(entry).some(n => n !== '.DS_Store')) throw new Error(`${p} is not empty`)
                // rmdir fails if a file appeared since the check, instead of deleting it with the folder
                fs.rmSync(path.join(entry, '.DS_Store'), { force: true })
                fs.rmdirSync(entry)
              } else {
                if (!projectFile(p)) throw new Error(`only ${TYPES} files can be deleted`)
                fs.unlinkSync(entry) // a link goes, its target stays
              }
              return res.end('ok')
            }
            if (req.method === 'PUT') {
              if (!projectFile(p)) throw new Error(`only ${TYPES} files can be written`)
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
          res.statusCode = e instanceof HttpError ? e.status : 400
          res.end((e as Error).message)
        }
      })
    },
  }
}
