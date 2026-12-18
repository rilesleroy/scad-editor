import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'

// Same fakes as agent.test.ts: a fake store, model and voice client.
const st = vi.hoisted(() => ({
  files: new Map<string, string>(),
  active: { value: 'a.scad' as string | null },
  result: { value: null as unknown },
  boards: new Map<string, string>(),
  schematics: new Map<string, string>(),
  evalNow: null as null | (() => Promise<unknown>),
  readFileImpl: null as null | ((p: string) => Promise<string>),
  journal: { open: false, wrote: [] as string[] },
}))
vi.mock('../src/ui/store', () => ({
  isModel: (p: string | null | undefined) => !!p && /\.scad$/i.test(p),
  active: st.active, result: st.result, fileText: (p: string) => st.files.get(p),
  boards: st.boards, schematics: st.schematics, dirty: { value: false }, open: () => {},
  project: { value: null },
  files: { get value() { return [...st.files.keys(), ...st.boards.keys(), ...st.schematics.keys()].sort() } },
  scopedFiles: { get value() { return [...st.files.keys(), ...st.boards.keys(), ...st.schematics.keys()].sort() } },
  applyFile: async (p: string, next: string) => { st.files.set(p, next); if (st.journal.open) st.journal.wrote.push(p) },
  beginJournal: () => { st.journal.open = true; st.journal.wrote = [] },
  endJournal: () => { st.journal.open = false; return new Map(st.journal.wrote.map(p => [p, null])) },
  revert: async () => {}, holdFileEvents: () => () => {},
  evalNow: () => st.evalNow?.() ?? Promise.resolve(st.result.value),
  readFile: async (p: string) => st.readFileImpl ? st.readFileImpl(p) : (st.files.get(p) ?? (() => { throw new Error(`no such file: ${p}`) })()),
}))
vi.mock('../src/agent/prompt', () => ({
  systemPrompt: () => 'SYS',
  ideContext: () => '',
  workerContext: (files: string[]) => `worker context for: ${files.join(', ')}`,
}))
vi.mock('../src/agent/verification', () => ({
  summarizeVerification: (files: { path: string; status: string; details: string[] }[], repairs: number) => {
    if (!files.length) return { status: 'unverified', files: [], repairs }
    const status = files.some(f => f.status === 'failed') ? 'failed' : files.some(f => f.status === 'unverified') ? 'unverified' : 'passed'
    return { status, files, repairs }
  },
}))
vi.mock('../src/agent/tools', async orig => {
  const real = await orig<typeof import('../src/agent/tools')>()
  return { ...real, beginVerificationRun: vi.fn(), changedPathsSinceRun: vi.fn(() => []), verifyFiles: vi.fn(async () => []) }
})
vi.mock('../src/agent/llm', async orig => ({ ...(await orig<object>()), callModel: vi.fn() }))
vi.mock('@elevenlabs/client', () => ({ Conversation: { startSession: vi.fn() } }))

import { callModel } from '../src/agent/llm'
import {
  chatError, chatId, chosenModels, chats, deleteChat, keys, lastEdit, loadChat, messages, modelList, modelListError,
  newChat, providerId, refreshKeys, running, runVerification, saveKey, send, setModel, setProvider,
} from '../src/agent/chat'
import { DEFAULT_LLM_PROVIDER, getAgentSetupStatus, isAuthError, normalizeProviderId } from '../src/agent/setup'
import { stopVoice } from '../src/agent/voice'

const deferred = <T,>() => {
  let resolve!: (v: T) => void
  const promise = new Promise<T>(r => { resolve = r })
  return { promise, resolve }
}
const json = (v: unknown, status = 200) => new Response(JSON.stringify(v), { status, headers: { 'content-type': 'application/json' } })
const endTurn = { role: 'assistant' as const, text: 'ok', calls: [], stop: 'end_turn', model: 'm' }
const keyOf = (id: string, hasKey: boolean) => ({ id, hasKey, hint: '', source: null as null })

let fetches: string[]
let route: (url: string, init?: RequestInit) => Promise<Response> | Response
beforeEach(() => {
  fetches = []
  route = () => json({})
  vi.stubGlobal('fetch', async (url: string, init?: RequestInit) => {
    fetches.push(`${init?.method ?? 'GET'} ${url}`)
    return route(url, init)
  })
  st.files.set('a.scad', 'cube(10);')
  st.result.value = { ok: true, diags: [], parts: [], checks: [], echo: [], stats: { evalMs: 5, geomMs: 0, nodes: 1 } }
  st.evalNow = null
  st.journal.open = false
  st.journal.wrote = []
  st.readFileImpl = null
  vi.mocked(callModel).mockReset()
  vi.mocked(callModel).mockResolvedValue(endTurn)
  messages.value = []
  chats.value = []
  chatId.value = null
  lastEdit.value = null
  runVerification.value = null
  running.value = false
  chatError.value = null
  modelList.value = []
  modelListError.value = null
  chosenModels.value = {}
  providerId.value = 'anthropic'
  keys.value = []
})
afterEach(async () => {
  await stopVoice(false)
  vi.unstubAllGlobals()
})

describe('getAgentSetupStatus', () => {
  const base = { providerId: 'anthropic', model: 'claude-opus-5-5', needsKey: true, hasKey: true, modelListError: null as string | null, chatError: null as string | null }

  test('ready when a key and model are present, regardless of upstream guarantee', () => {
    expect(getAgentSetupStatus(base)).toEqual({ kind: 'ready', message: '' })
    expect(getAgentSetupStatus({ ...base, modelListError: '429 Too Many Requests' }).kind).toBe('ready')
  })

  test('missing-key when a key is required but absent', () => {
    const s = getAgentSetupStatus({ ...base, hasKey: false })
    expect(s.kind).toBe('missing-key')
    expect(s.message).toContain('needs an API key')
  })

  test('missing-model when nothing is picked (and the key is fine)', () => {
    const s = getAgentSetupStatus({ ...base, model: '' })
    expect(s.kind).toBe('missing-model')
    expect(s.message).toContain('Pick a model')
  })

  test('no-key provider without a model is missing-model, not missing-key', () => {
    const s = getAgentSetupStatus({ ...base, providerId: 'ollama', needsKey: false, hasKey: false, model: '' })
    expect(s.kind).toBe('missing-model')
  })

  test('auth-error wins over missing-model when the key is known-rejected', () => {
    const s = getAgentSetupStatus({ ...base, model: '', modelListError: '401 invalid x-api-key' })
    expect(s.kind).toBe('auth-error')
    expect(s.message).toContain('rejected the stored key')
  })

  test('auth error is seen from the model list or the chat error', () => {
    expect(getAgentSetupStatus({ ...base, modelListError: 'unauthorized' }).kind).toBe('auth-error')
    expect(getAgentSetupStatus({ ...base, chatError: 'Incorrect API key provided' }).kind).toBe('auth-error')
    expect(getAgentSetupStatus({ ...base, chatError: 'Could not authenticate with the Anthropic API' }).kind).toBe('auth-error')
  })

  test('rate limits and listing 404s are never auth errors', () => {
    expect(getAgentSetupStatus({ ...base, modelListError: '429 Too Many Requests' }).kind).toBe('ready')
    expect(getAgentSetupStatus({ ...base, modelListError: '404 Not Found' }).kind).toBe('ready')
    expect(getAgentSetupStatus({ ...base, modelListError: 'The model does not support tools' }).kind).toBe('ready')
    expect(getAgentSetupStatus({ ...base, chatError: 'Stopped after 30 steps' }).kind).toBe('ready')
    expect(getAgentSetupStatus({ ...base, chatError: 'invalid_request_error' }).kind).toBe('ready')
  })

  test('unknown or voice providers return an actionable missing-key, never crash', () => {
    const unknown = getAgentSetupStatus({ ...base, providerId: 'nope', hasKey: false })
    expect(unknown.kind).toBe('missing-key')
    expect(unknown.message).toContain('not a configured LLM provider')
    const voice = getAgentSetupStatus({ ...base, providerId: 'elevenlabs', hasKey: false })
    expect(voice.kind).toBe('missing-key')
  })
})

describe('isAuthError', () => {
  test('credential rejections are auth', () => {
    for (const e of ['401 invalid x-api-key', 'unauthorized', 'Authentication failed', 'authentication required', 'Incorrect API key provided', 'The provided API key is invalid', 'invalid x-api-key', 'Could not authenticate with the API', '403 Forbidden']) {
      expect(isAuthError(e), e).toBe(true)
    }
  })
  test('non-credential failures are not auth', () => {
    for (const e of ['429 Too Many Requests', '404 Not Found', 'The model does not support tools', 'context length exceeded', 'invalid_request_error', 'Stopped after 30 steps']) {
      expect(isAuthError(e), e).toBe(false)
    }
  })
})

describe('normalizeProviderId', () => {
  test('valid LLM providers pass through; voice/stale/empty fall back to the default', () => {
    expect(normalizeProviderId('openai')).toBe('openai')
    expect(normalizeProviderId('anthropic')).toBe('anthropic')
    expect(normalizeProviderId('voice')).toBe(DEFAULT_LLM_PROVIDER)
    expect(normalizeProviderId('elevenlabs')).toBe(DEFAULT_LLM_PROVIDER)
    expect(normalizeProviderId('stale')).toBe(DEFAULT_LLM_PROVIDER)
    expect(normalizeProviderId('')).toBe(DEFAULT_LLM_PROVIDER)
  })
})

describe('provider/model guards', () => {
  test('setProvider ignores unknown and voice ids', () => {
    setProvider('voice')
    expect(providerId.value).toBe('anthropic')
    setProvider('stale')
    expect(providerId.value).toBe('anthropic')
  })

  test('setProvider and setModel are locked while a run is in flight', () => {
    running.value = true
    setProvider('openai')
    setModel('x')
    expect(providerId.value).toBe('anthropic')
    expect(chosenModels.value['anthropic']).toBeUndefined()
    running.value = false
  })

  test('setProvider accepts a valid LLM id and clears the old provider error', () => {
    chatError.value = 'old provider error'
    setProvider('openai')
    expect(providerId.value).toBe('openai')
    expect(chatError.value).toBeNull()
  })

  test('setModel records the choice for the current provider', () => {
    setModel('gpt-4o')
    expect(chosenModels.value['anthropic']).toBe('gpt-4o')
  })
})

describe('send setup guards', () => {
  test('before keys load, send proceeds even with no key (conservative, preserves prior behavior)', async () => {
    await send('hi')
    expect(callModel).toHaveBeenCalledTimes(1)
    expect(chatError.value).toBeNull()
  })

  test('refreshKeys surfaces failure instead of silently clearing', async () => {
    route = () => new Response('boom', { status: 500 })
    await expect(refreshKeys()).rejects.toThrow(/couldn't load keys/)
    expect(keys.value).toEqual([]) // untouched
  })

  test('send is blocked with a clear status when the loaded server state has no key', async () => {
    route = () => json([keyOf('anthropic', false)])
    await refreshKeys()
    await send('hi')
    expect(callModel).not.toHaveBeenCalled()
    expect(chatError.value).toContain('needs an API key')
  })

  test('send is blocked when the key is known-rejected, and never silently switches provider', async () => {
    route = () => json([keyOf('anthropic', true)])
    await refreshKeys()
    modelListError.value = '401 invalid x-api-key'
    await send('hi')
    expect(callModel).not.toHaveBeenCalled()
    expect(chatError.value).toContain('rejected the stored key')
    expect(providerId.value).toBe('anthropic') // no autofallback
  })

  test('send proceeds when keys are loaded and the setup is healthy', async () => {
    route = () => json([keyOf('anthropic', true)])
    await refreshKeys()
    await send('hi')
    expect(callModel).toHaveBeenCalledTimes(1)
    expect(chatError.value).toBeNull()
  })

  test('saveKey marks keys loaded and applies to the current provider', async () => {
    route = (_url, init) => init?.method === 'PUT' ? json([keyOf('anthropic', true)]) : json([])
    await saveKey('anthropic', 'sk-ant-xxx')
    expect(keys.value.find(k => k.id === 'anthropic')?.hasKey).toBe(true)
  })
})

describe('session metadata', () => {
  test('persist saves provider and model alongside the frozen system/history', async () => {
    const bodies: any[] = []
    route = (_url, init) => {
      if (init?.method === 'PUT') bodies.push(JSON.parse(String(init.body)))
      return json([keyOf('anthropic', true)])
    }
    await refreshKeys() // keys loaded and healthy so the send guard lets us through
    await send('hi')
    await vi.waitFor(() => expect(bodies.length).toBe(2))
    const saved = bodies.at(-1)
    expect(saved.provider).toBe('anthropic')
    expect(saved.model).toBe('claude-opus-5-5')
    expect(saved.system).toBe('SYS')
    expect(saved.messages.map((m: any) => m.role)).toEqual(['user', 'assistant'])
  })

  test('loadChat restores a validated provider+model', async () => {
    route = () => json({ system: 'SYS', messages: [{ role: 'user', text: 'x', shown: 'x' }], provider: 'openai', model: 'gpt-4o' })
    await loadChat('old')
    expect(providerId.value).toBe('openai')
    expect(chosenModels.value['openai']).toBe('gpt-4o')
    expect(chatId.value).toBe('old')
    expect(messages.value).toHaveLength(1)
  })

  test('legacy chats without provider/model keep the current selection', async () => {
    chosenModels.value = { anthropic: 'claude-opus-5-5' }
    route = () => json({ system: 'SYS', messages: [{ role: 'user', text: 'x', shown: 'x' }] })
    await loadChat('old')
    expect(providerId.value).toBe('anthropic')
    expect(chosenModels.value).toEqual({ anthropic: 'claude-opus-5-5' })
  })

  test('voice or unknown saved providers are never restored', async () => {
    route = () => json({ system: 'SYS', messages: [{ role: 'user', text: 'x', shown: 'x' }], provider: 'voice', model: 'florence' })
    await loadChat('voice')
    expect(providerId.value).toBe('anthropic')
    route = () => json({ system: 'SYS', messages: [{ role: 'user', text: 'x', shown: 'x' }], provider: 'stale', model: 'm' })
    await loadChat('stale')
    expect(providerId.value).toBe('anthropic')
    expect(Object.keys(chosenModels.value)).toHaveLength(0)
  })

  test('a new chat while a load is in flight cancels the load', async () => {
    const r = deferred<Response>()
    route = () => r.promise
    const load = loadChat('old')
    newChat()
    r.resolve(json({ system: 'OLD', messages: [{ role: 'user', text: 'old', shown: 'old' }], provider: 'openai', model: 'gpt-4o' }))
    await load
    expect(messages.value).toEqual([])
    expect(chatId.value).toBeNull()
    expect(providerId.value).toBe('anthropic')
  })

  test('a send started while a load is in flight still owns the conversation', async () => {
    const r = deferred<Response>()
    route = () => r.promise
    const load = loadChat('old')
    running.value = true
    r.resolve(json({ system: 'OLD', messages: [{ role: 'user', text: 'old', shown: 'old' }] }))
    await load
    running.value = false
    expect(chatId.value).not.toBe('old')
    expect(messages.value).toEqual([])
  })

  test('of two concurrent loads, the latest selection wins even if an older one resolves first', async () => {
    const a = deferred<Response>(), b = deferred<Response>()
    route = (url) => {
      if (url.includes('id=old')) return a.promise
      if (url.includes('id=new')) return b.promise
      return json({})
    }
    const oldLoad = loadChat('old')
    const newLoad = loadChat('new') // the newer selection
    a.resolve(json({ system: 'OLD', messages: [{ role: 'user', text: 'old', shown: 'old' }], provider: 'openai', model: 'gpt-4o' }))
    await oldLoad
    b.resolve(json({ system: 'NEW', messages: [{ role: 'user', text: 'new', shown: 'new' }], provider: 'openai', model: 'gpt-4o' }))
    await newLoad
    expect(messages.value).toEqual([{ role: 'user', text: 'new', shown: 'new' }])
    expect(chatId.value).toBe('new')
  })

  test('a provider/model switch before the save queue drains never rewrites the earlier chat', async () => {
    const bodies: any[] = []
    const gates: (() => void)[] = []
    keys.value = [keyOf('anthropic', true)] // send's key guard may already be armed by earlier tests
    route = (_url, init) => {
      if (init?.method === 'PUT') {
        bodies.push(JSON.parse(String(init.body)))
        const g = deferred<Response>()
        gates.push(() => g.resolve(json({})))
        return g.promise
      }
      return json([])
    }
    await send('hi')
    // the first save (the user message) is queued; switch provider/model before it drains
    await vi.waitFor(() => expect(bodies.length).toBe(1))
    setProvider('openai')
    setModel('gpt-4o')
    expect(providerId.value).toBe('openai')
    gates.shift()!() // release the first PUT; the second save gets queued and captured
    await vi.waitFor(() => expect(bodies.length).toBe(2))
    gates.shift()!() // release the second PUT
    await vi.waitFor(() => expect(fetches.filter(f => f.startsWith('PUT')).length).toBe(2))
    const saved = bodies.at(-1)
    expect(saved.provider).toBe('anthropic') // snapshot from when the reply was appended, not drain time
    expect(saved.model).toBe('claude-opus-5-5')
    expect(saved.title).toBe('hi')
  })

  test('loadChat clears a stale auth error and refreshes the model catalog for the restored provider', async () => {
    keys.value = [keyOf('anthropic', true), keyOf('openai', true)]
    modelListError.value = '401 invalid x-api-key' // the previous provider's key was rejected
    modelList.value = ['claude-opus-5-5']
    const chat = { system: 'SYS', messages: [{ role: 'user', text: 'x', shown: 'x' }], provider: 'openai', model: 'gpt-4o' }
    route = (url) => {
      if (url.startsWith('/api/chat')) return json(chat)
      if (url.includes('/llm/openai/')) return json({ data: [{ id: 'gpt-4o', created: 1 }, { id: 'gpt-5', created: 2 }] })
      return json({})
    }
    await loadChat('mercury')
    expect(providerId.value).toBe('openai')
    expect(chosenModels.value['openai']).toBe('gpt-4o')
    expect(modelListError.value).toBeNull() // the old 401 must not keep blocking the restored provider
    await vi.waitFor(() => expect(modelList.value).toEqual(['gpt-5', 'gpt-4o']))
    expect(fetches.some(f => f.includes('/llm/openai/'))).toBe(true) // a fresh catalog was requested
  })

  test('deleteChat still works and re-lists after deletion', async () => {
    route = (_url, init) => init?.method === 'DELETE' ? json({}) : json([])
    await deleteChat('gone')
    expect(fetches.some(f => f.startsWith('DELETE'))).toBe(true)
    expect(fetches.some(f => f.startsWith('GET /api/chats'))).toBe(true)
  })
})
