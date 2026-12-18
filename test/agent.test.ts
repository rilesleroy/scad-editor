import { readFileSync } from 'node:fs'
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'

// the agent modules against a fake store, model and voice client
const st = vi.hoisted(() => ({
  files: new Map<string, string>(),
  active: { value: 'a.scad' as string | null },
  result: { value: null as unknown },
  boards: new Map<string, string>(),
  schematics: new Map<string, string>(),
  evalNow: null as null | (() => Promise<unknown>),
  readFileImpl: null as null | ((p: string) => Promise<string>),
  // the agent's write journal, like store.ts: open while a run records what it wrote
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
  return {
    ...real,
    beginVerificationRun: vi.fn(),
    changedPathsSinceRun: vi.fn(() => []),
    verifyFiles: vi.fn(async () => []),
  }
})
vi.mock('../src/agent/llm', async orig => ({ ...(await orig<object>()), callModel: vi.fn() }))
vi.mock('@elevenlabs/client', () => ({ Conversation: { startSession: vi.fn() } }))

import { Conversation } from '@elevenlabs/client'
import { callModel, EDIT, type AssistantMsg } from '../src/agent/llm'
import { answerProposal, chatError, chatId, chats, deleteChat, isRisky, lastEdit, loadChat, messages, newChat, proposal, running, runVerification, send, stop } from '../src/agent/chat'
import { beginVerificationRun, changedPathsSinceRun, report, resetReports, runTool, verifyFiles } from '../src/agent/tools'
import { plan, refreshVoiceContext, startVoice, stopVoice, transcript, voiceError, voiceStatus } from '../src/agent/voice'

const startSession = vi.mocked(Conversation.startSession)
const deferred = <T,>() => {
  let resolve!: (v: T) => void
  const promise = new Promise<T>(r => { resolve = r })
  return { promise, resolve }
}
const json = (v: unknown, status = 200) => new Response(JSON.stringify(v), { status, headers: { 'content-type': 'application/json' } })
const evalResult = (ms: number) => ({ ok: true, diags: [], parts: [], checks: [], echo: [], stats: { evalMs: ms, geomMs: 0, nodes: 1 } })

type Opts = any // the callbacks voice.ts passes; only onConnect/onDisconnect are driven here
const fakeConv = () => ({ sendContextualUpdate: vi.fn(), endSession: vi.fn(async () => {}) })

let fetches: string[]
let route: (url: string, init?: RequestInit) => Promise<Response> | Response
beforeEach(() => {
  fetches = []
  route = () => json({ signed_url: 'wss://x' })
  vi.stubGlobal('fetch', async (url: string, init?: RequestInit) => {
    fetches.push(`${init?.method ?? 'GET'} ${url}`)
    return route(url, init)
  })
  st.files.set('a.scad', 'cube(10);')
  st.result.value = evalResult(5)
  st.evalNow = null
  st.journal.open = false
  st.journal.wrote = []
  st.readFileImpl = null
  vi.mocked(callModel).mockReset()
  vi.mocked(beginVerificationRun).mockClear()
  vi.mocked(changedPathsSinceRun).mockReturnValue([])
  vi.mocked(verifyFiles).mockReset()
  vi.mocked(verifyFiles).mockResolvedValue([])
  messages.value = []
  chats.value = []
  chatId.value = null
  lastEdit.value = null
  runVerification.value = null
  running.value = false
})
afterEach(async () => {
  await stopVoice(false)
  vi.unstubAllGlobals()
  startSession.mockReset()
})

describe('voice', () => {
  test('the model context goes out once the call is up, and a no-op re-eval does not resend it', async () => {
    const conv = fakeConv()
    // like @elevenlabs/client: onConnect fires before startSession returns
    startSession.mockImplementation(async (o: Opts) => { o.onConnect?.(); return conv as never })
    await startVoice()
    expect(voiceStatus.value).toBe('listening')
    expect(conv.sendContextualUpdate).toHaveBeenCalledTimes(1)
    expect(conv.sendContextualUpdate.mock.calls[0][0]).toContain('cube(10);')
    st.result.value = evalResult(9) // same model, different eval time
    refreshVoiceContext()
    expect(conv.sendContextualUpdate).toHaveBeenCalledTimes(1)
    st.files.set('a.scad', 'cube(20);')
    refreshVoiceContext()
    expect(conv.sendContextualUpdate).toHaveBeenCalledTimes(2)
  })

  test('a connect that finishes after Cancel hangs up, and its disconnect leaves the newer call alone', async () => {
    const a = deferred<ReturnType<typeof fakeConv>>(), b = deferred<ReturnType<typeof fakeConv>>()
    const opts: Opts[] = []
    startSession.mockImplementationOnce(o => { opts.push(o); return a.promise as never })
      .mockImplementationOnce(o => { opts.push(o); return b.promise as never })
    const first = startVoice()
    await vi.waitFor(() => expect(startSession).toHaveBeenCalledTimes(1))
    await stopVoice(false)
    const second = startVoice()
    await vi.waitFor(() => expect(startSession).toHaveBeenCalledTimes(2))
    const convB = fakeConv(), convA = fakeConv()
    b.resolve(convB)
    await second
    a.resolve(convA)
    await first
    expect(convA.endSession).toHaveBeenCalled()
    expect(voiceStatus.value).toBe('listening')
    opts[0].onDisconnect?.()
    expect(voiceStatus.value).toBe('listening')
    await stopVoice(false)
    expect(convB.endSession).toHaveBeenCalled()
  })

  test('a call that fails to connect keeps the last transcript and plan', async () => {
    transcript.value = [{ role: 'user', text: 'make it taller' }]
    plan.value = '## Goal'
    route = () => json({ error: { message: 'no key' } }, 401)
    await startVoice()
    expect(voiceError.value).toBe('no key')
    expect(plan.value).toBe('## Goal')
    expect(transcript.value).toHaveLength(1)
  })
})

describe('chat history', () => {
  test('a send that starts while a saved chat loads keeps its conversation', async () => {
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

  test('delete waits for saves still in flight', async () => {
    vi.mocked(callModel).mockResolvedValue({ role: 'assistant', text: 'ok', calls: [], stop: 'end_turn', model: 'm' })
    const puts: (() => void)[] = []
    route = (_url, init) => init?.method === 'PUT' ? new Promise(res => puts.push(() => res(json({})))) : json([])
    await send('hi')
    const id = chatId.value!
    const del = deleteChat(id)
    await new Promise(r => setTimeout(r, 0))
    expect(fetches.some(f => f.startsWith('DELETE'))).toBe(false)
    while (puts.length) { puts.shift()!(); await new Promise(r => setTimeout(r, 0)) }
    await del
    const methods = fetches.filter(f => !f.startsWith('GET')).map(f => f.split(' ')[0])
    expect(methods).toEqual(['PUT', 'PUT', 'DELETE'])
  })
})

describe('tool output limits', () => {
  test('view of a huge file is cut, with a pointer to view_range', async () => {
    st.files.set('big.scad', Array.from({ length: 5000 }, () => 'p'.repeat(100)).join('\n'))
    const out = await runTool(EDIT, { command: 'view', path: 'big.scad' })
    expect(out.text.length).toBeLessThan(101_000)
    expect(out.text).toMatch(/in line \d+ of 5000; use view_range/)
  })

  test('long echo lines are cut in the report', () => {
    const text = report({ ...evalResult(1), echo: ['x'.repeat(10_000)] } as never)
    expect(Math.max(...text.split('\n').map(l => l.length))).toBeLessThan(600)
  })

  test('edit reports leave out what the agent already saw, until a new chat', () => {
    const part = { name: 'case', kind: 'printed', count: 1, bbox: [[0, 0, 0], [10, 10, 10]], bodies: 1, volume: 1000 }
    const r = (wall: number, flat: boolean) => ({
      ...evalResult(1), parts: [part], echo: ['ECHO: hi'],
      checks: [{ label: 'walls', pass: true, detail: `wall = ${wall}` }, { label: 'flat', pass: flat }, { label: 'one body', pass: true }],
    }) as never
    resetReports()
    expect(report(r(2, false), true)).toContain('check ✓ one body') // first report is full
    const next = report(r(3, false), true)
    expect(next).toContain('check ✓ walls (wall = 3)') // changed value
    expect(next).toContain('check ✗ flat') // failing checks always stay
    expect(next).not.toContain('one body')
    expect(next).not.toContain('part "case"')
    expect(next).not.toContain('ECHO: hi')
    expect(next).toContain('unchanged since the last report: 1 passing checks, 1 parts, 1 echo lines')
    expect(report(r(3, true), false)).toContain('part "case"') // status stays full
    resetReports()
    expect(report(r(3, true), true)).toContain('check ✓ one body')
  })

  test('a report the user stopped before the agent got it is not counted as seen', async () => {
    const r = { ...evalResult(1), checks: [{ label: 'one body', pass: true }] } as never
    resetReports()
    route = () => json([])
    const ev = deferred<unknown>()
    st.evalNow = () => ev.promise
    // a single small in-place edit: a quick fix, so it runs without the proposal gate
    vi.mocked(callModel).mockResolvedValueOnce({ role: 'assistant', text: '', calls: [{ id: 'c', name: EDIT, input: { command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(11);' } }], stop: 'tool_use', model: 'm' })
    const sent = send('edit it')
    await vi.waitFor(() => expect(st.files.get('a.scad')).toBe('cube(11);'))
    stop()
    ev.resolve(r) // the edit finishes after the stop; its report never reached the agent
    await sent
    // the stop cleared the dedupe state, so the next report is full again
    expect(report(r, true)).toContain('check ✓ one body')
  })

  test('a tool still in flight when stopped keeps its late write in the journal', async () => {
    const ev = deferred<unknown>()
    st.evalNow = () => ev.promise
    vi.mocked(callModel).mockResolvedValueOnce({ role: 'assistant', text: '', calls: [{ id: 'c', name: EDIT, input: { command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(20);' } }], stop: 'tool_use', model: 'm' })
    const sent = send('edit it')
    await vi.waitFor(() => expect(st.files.get('a.scad')).toBe('cube(20);'))
    stop()
    let done = false
    void sent.then(() => { done = true })
    await new Promise(res => setTimeout(res, 10))
    // the run is no longer running, but it still holds the journal and verification open for the stopped tool
    expect(running.value).toBe(true)
    expect(done).toBe(false)
    expect(st.journal.open).toBe(true)
    ev.resolve(evalResult(1))
    await sent
    expect(st.journal.open).toBe(false)
    expect(running.value).toBe(false)
    expect([...(lastEdit.value ?? new Map<string, string | null>()).keys()]).toEqual(['a.scad'])
    expect(runVerification.value?.status).toBe('unverified') // a stop never claims a pass
  })
})

describe('risky changes', () => {
  let seq = 0
  const call = (name: string, input: Record<string, unknown>) => ({ id: `c${++seq}`, name, input })

  test('a read-only batch of views is a quick fix', () => {
    expect(isRisky([
      call(EDIT, { command: 'view', path: 'a.scad' }),
      call(EDIT, { command: 'view', path: 'b.scad' }),
      call(EDIT, { command: 'view', path: 'chair/seat.scad' }),
    ])).toEqual({ risky: false, summary: 'quick fix' })
    expect(isRisky([])).toEqual({ risky: false, summary: 'quick fix' })
  })

  test('views do not count as files; two edited files, a create and a big edit are risky', () => {
    const view = call(EDIT, { command: 'view', path: 'b.scad' })
    expect(isRisky([view, call(EDIT, { command: 'str_replace', path: 'a.scad', old_str: 'x', new_str: 'y' })]).risky).toBe(false)
    expect(isRisky([
      call(EDIT, { command: 'str_replace', path: 'a.scad', old_str: 'x', new_str: 'y' }),
      view,
      call(EDIT, { command: 'insert', path: 'c.scad', insert_line: 0, insert_text: 'z' }),
    ])).toEqual({ risky: true, summary: 'Proposed change: 2 files' })
    expect(isRisky([call(EDIT, { command: 'create', path: 'n.scad', file_text: 'cube(1);' })])).toEqual({ risky: true, summary: 'Proposed change: 1 file create' })
    expect(isRisky([call(EDIT, { command: 'insert', path: 'a.scad', insert_line: 1, insert_text: 'y'.repeat(501) })]).summary).toBe('Proposed change: a >500 char edit')
  })

  test('delegate is risky and says how many agents it spawns', () => {
    expect(isRisky([call('delegate', { task: 'split it', agents: 3 })])).toEqual({ risky: true, summary: 'Proposed change: delegate to 3 agents' })
    expect(isRisky([call('delegate', { task: 'split it' })])).toEqual({ risky: true, summary: 'Proposed change: delegate to 2 agents' })
    expect(isRisky([call('delegate', { task: 'x', agents: 99 })]).summary).toBe('Proposed change: delegate to 6 agents')
  })
})

describe('proposal gate', () => {
  const create: AssistantMsg = { role: 'assistant', text: '', calls: [{ id: 'c', name: EDIT, input: { command: 'create', path: 'new.scad', file_text: 'cube(1);' } }], stop: 'tool_use', model: 'm' }

  test('pressing stop answers the model with a stop, not a decline', async () => {
    vi.mocked(callModel).mockResolvedValueOnce(create)
    const sent = send('make it')
    await vi.waitFor(() => expect(proposal.value?.summary).toBe('Proposed change: 1 file create'))
    stop()
    await sent
    const tool = messages.value.find(m => m.role === 'tool')
    expect(tool?.role === 'tool' && tool.results[0].text).toBe('not applied: the user pressed stop')
    expect(st.files.has('new.scad')).toBe(false) // nothing was written
    expect(proposal.value).toBeNull()
  })

  test('a proposal nobody answers times out as declined', async () => {
    vi.useFakeTimers()
    try {
      vi.mocked(callModel).mockResolvedValueOnce(create)
        .mockResolvedValueOnce({ role: 'assistant', text: 'ok', calls: [], stop: 'end_turn', model: 'm' })
      const sent = send('make it')
      await vi.advanceTimersByTimeAsync(0)
      expect(proposal.value).not.toBeNull()
      await vi.advanceTimersByTimeAsync(5 * 60_000)
      await sent
      expect(proposal.value).toBeNull()
      const tool = messages.value.find(m => m.role === 'tool')
      expect(tool?.role === 'tool' && tool.results[0].text).toBe('not applied: you declined this change')
      expect(st.files.has('new.scad')).toBe(false)
    } finally {
      vi.useRealTimers()
    }
  })

  test('starting a new chat resolves a proposal left pending', async () => {
    vi.mocked(callModel).mockResolvedValue({ role: 'assistant', text: 'ok', calls: [], stop: 'end_turn', model: 'm' })
    vi.mocked(callModel).mockResolvedValueOnce(create)
    const sent = send('make it')
    await vi.waitFor(() => expect(proposal.value).not.toBeNull())
    running.value = false // as if the run's teardown had already happened: the gate must still not hang
    newChat()
    expect(proposal.value).toBeNull()
    await sent // the waiting run was released, and it did not write
    expect(st.files.has('new.scad')).toBe(false)
  })
})

describe('chat persistence', () => {
  test('images stay in memory but are not saved, and the list updates without a re-list', async () => {
    messages.value = [{ role: 'tool', results: [{ id: 'r', name: 'render', text: 'views: iso', image: 'data:image/png;base64,AAAA' }] }]
    vi.mocked(callModel).mockResolvedValue({ role: 'assistant', text: 'ok', calls: [], stop: 'end_turn', model: 'm' })
    const bodies: any[] = []
    route = (_url, init) => {
      if (init?.method === 'PUT') bodies.push(JSON.parse(String(init.body)))
      return json({})
    }
    await send('hi')
    await vi.waitFor(() => expect(bodies.length).toBe(2)) // the user message, then the reply
    const saved = bodies.at(-1).messages.find((m: any) => m.role === 'tool').results[0]
    expect(saved.text).toBe('views: iso')
    expect(saved.image).toBeUndefined()
    // the session still has the image for the UI and the next turn
    const inMemory = messages.value.find(m => m.role === 'tool')
    expect(inMemory?.role === 'tool' && inMemory.results[0].image).toBe('data:image/png;base64,AAAA')
    await vi.waitFor(() => expect(chats.value).toHaveLength(1))
    expect(chats.value[0].id).toBe(chatId.value)
    expect(chats.value[0].title).toBe('hi')
    expect(fetches.filter(f => f.startsWith('GET /api/chats'))).toEqual([])
  })
})


describe('electronics tools', () => {
  const fixture = (f: string) => readFileSync(new URL(`./fixtures/${f}`, import.meta.url), 'utf8')
  const DIVIDER = 'divider\nV1 in 0 10\nR1 in out 1k\nR2 out 0 3k\n.op\n.end\n'

  test('writing a .cir answers with a simulation summary', async () => {
    const out = await runTool(EDIT, { command: 'create', path: 'rc.cir', file_text: fixture('circuits/rc_lowpass.cir') })
    expect(out.isError).toBeFalsy()
    expect(st.files.get('rc.cir')).toContain('R1 in out 1k')
    expect(out.text).toMatch(/^created rc\.cir/)
    expect(out.text).toContain('# .ac')
    expect(out.text).toMatch(/v\(out\):.*-3 dB \(high\) at 1\.5\d kHz/)
    expect(out.text).toMatch(/# \.tran[\s\S]*v\(out\): min 0 V · max 1 V · final 1 V · avg 900 mV/) // 1 − τ/T
  })

  test('simulate reports the operating point, with line numbers on errors', async () => {
    st.files.set('div.cir', DIVIDER)
    const out = await runTool('simulate', { path: 'div.cir' })
    expect(out.text).toContain('v(out) = 7.5 V')
    st.files.set('bad.cir', 'bad\nV1 in 0 1\nR1 in 0 abc\n.op\n')
    expect((await runTool('simulate', { path: 'bad.cir' })).text).toMatch(/error L3: R1/)
  })

  test('simulate samples a DC sweep at the requested points', async () => {
    st.files.set('sweep.cir', DIVIDER.replace('.op', '.dc V1 0 10 1'))
    const out = await runTool('simulate', { path: 'sweep.cir', probes: ['out'], at: [4] })
    expect(out.text).toMatch(/v\(out\): min 0 V · max 7\.5 V · final 7\.5 V · avg 3\.75 V · @4 V 3 V/)
  })

  test('board_info summarises the sensor board', async () => {
    st.boards.set('sensor/sensor.kicad_pcb', fixture('sensor.kicad_pcb'))
    const out = await runTool('board_info', { path: 'sensor/sensor.kicad_pcb' })
    expect(out.isError).toBeFalsy()
    expect(out.text.length).toBeLessThan(8200)
    expect(out.text).toMatch(/^U1 AMS1117-3\.3 Package_TO_SOT_SMD:SOT-223-3_TabPin2 top .* 600 mW$/m)
    expect(out.text).toMatch(/^D1 LED .* bottom /m)
    expect(out.text).toContain('# DRC: 0 errors')
    expect(out.text).toMatch(/^GND: \d+ pads$/m)
    const nets = await runTool('board_info', { path: 'sensor/sensor.kicad_pcb', detail: 'nets' })
    expect(nets.text).toMatch(/^\/SDA: \d+ pads \(.*U2\.1.*\)$/m)
    expect((await runTool('board_info', { path: 'nope.kicad_pcb' })).isError).toBe(true)
  })

  test('schematic_info lists the nets', async () => {
    st.schematics.set('sensor.kicad_sch', fixture('sensor.kicad_sch'))
    const out = await runTool('schematic_info', { path: 'sensor.kicad_sch', detail: 'nets' })
    for (const n of ['GND', '+5V', '+3V3', '/SDA', '/SCL', '/LED_A']) expect(out.text).toContain(`\n${n}: `)
    expect(out.text).toMatch(/^\/SDA: .*U2\.1/m)
    expect(out.text).toMatch(/^\/LED_A: .*R1\.2/m)
  })

  test('KiCad files are listed read-only and cannot be viewed', async () => {
    st.boards.set('sensor/sensor.kicad_pcb', fixture('sensor.kicad_pcb'))
    const out = await runTool(EDIT, { command: 'view', path: 'sensor/sensor.kicad_pcb' })
    expect(out.isError).toBe(true)
    expect(out.text).toContain('board_info')
    expect((await runTool(EDIT, { command: 'view', path: '' })).text).toContain('sensor/sensor.kicad_pcb (KiCad, read-only)')
    expect((await runTool(EDIT, { command: 'create', path: 'x.kicad_sch', file_text: '' })).isError).toBe(true)
  })
})

describe('verified completion', () => {
  const editTurn = (input: Record<string, unknown>) => ({ role: 'assistant' as const, text: '', calls: [{ id: 'c1', name: EDIT, input }], stop: 'tool_use', model: 'm' })
  const endTurn = (text = 'ok') => ({ role: 'assistant' as const, text, calls: [], stop: 'end_turn', model: 'm' })
  const repairMsgs = () => messages.value.filter(m => m.role === 'user' && m.shown === 'verification repair request')

  test('a run whose edits pass verification signals passed', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue(['a.scad'])
    vi.mocked(verifyFiles).mockResolvedValue([{ path: 'a.scad', status: 'passed', details: [] }])
    vi.mocked(callModel).mockResolvedValueOnce(editTurn({ command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(11);' }))
      .mockResolvedValueOnce(endTurn())
    await send('make it')
    expect(runVerification.value?.status).toBe('passed')
    expect(runVerification.value?.files).toEqual([{ path: 'a.scad', status: 'passed', details: [] }])
    expect(runVerification.value?.repairs).toBe(0)
  })

  test('a failing check sends one repair round and reverifies', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue(['a.scad'])
    vi.mocked(verifyFiles)
      .mockResolvedValueOnce([{ path: 'a.scad', status: 'failed', details: ['wall too thin'] }])
      .mockResolvedValueOnce([{ path: 'a.scad', status: 'passed', details: [] }])
    vi.mocked(callModel)
      .mockResolvedValueOnce(editTurn({ command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(12);' }))
      .mockResolvedValueOnce(endTurn()) // verify #1 fails → repair
      .mockResolvedValueOnce(editTurn({ command: 'str_replace', path: 'a.scad', old_str: 'cube(12);', new_str: 'cube(14);' }))
      .mockResolvedValueOnce(endTurn()) // verify #2 passes
    await send('make it sturdy')
    expect(callModel).toHaveBeenCalledTimes(4)
    expect(runVerification.value?.status).toBe('passed')
    expect(runVerification.value?.repairs).toBe(1)
    expect(repairMsgs()).toHaveLength(1)
    expect((repairMsgs()[0] as { text: string }).text).toContain('wall too thin')
  })

  test('two failed rounds end failed even though the model says done', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue(['a.scad'])
    vi.mocked(verifyFiles).mockResolvedValue([{ path: 'a.scad', status: 'failed', details: ['still broken'] }])
    vi.mocked(callModel)
      .mockResolvedValueOnce(editTurn({ command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(15);' }))
      .mockResolvedValueOnce(endTurn()) // fail → repair 1
      .mockResolvedValueOnce(editTurn({ command: 'str_replace', path: 'a.scad', old_str: 'cube(15);', new_str: 'cube(16);' }))
      .mockResolvedValueOnce(endTurn()) // fail → repair 2
      .mockResolvedValueOnce(endTurn('done')) // verify #3 still fails; no repairs left
    await send('fix it')
    expect(runVerification.value?.status).toBe('failed')
    expect(runVerification.value?.repairs).toBe(2)
    expect(repairMsgs()).toHaveLength(2)
  })

  test('no changed files ends unverified without a repair or an extra model call', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue([])
    vi.mocked(callModel).mockResolvedValueOnce(endTurn('ok'))
    await send('hi')
    expect(callModel).toHaveBeenCalledTimes(1)
    expect(runVerification.value?.status).toBe('unverified')
    expect(runVerification.value?.files).toEqual([])
    expect(repairMsgs()).toHaveLength(0)
  })

  test('unverified-only never triggers a repair', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue(['a.scad'])
    vi.mocked(verifyFiles).mockResolvedValue([{ path: 'a.scad', status: 'unverified', details: ['did not evaluate'] }])
    vi.mocked(callModel).mockResolvedValueOnce(endTurn())
    await send('hi')
    expect(callModel).toHaveBeenCalledTimes(1)
    expect(runVerification.value?.status).toBe('unverified')
    expect(repairMsgs()).toHaveLength(0)
  })

  test('a stop never leaves a stale pass', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue(['a.scad'])
    vi.mocked(verifyFiles).mockResolvedValue([{ path: 'a.scad', status: 'passed', details: [] }])
    vi.mocked(callModel).mockResolvedValueOnce(editTurn({ command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(20);' }))
    const sent = send('edit it')
    await vi.waitFor(() => expect(st.files.get('a.scad')).toBe('cube(20);'))
    stop()
    await sent
    expect(runVerification.value?.status).not.toBe('passed')
  })

  test('a new or loaded chat resets the verification card', async () => {
    runVerification.value = { status: 'passed', files: [], repairs: 1 }
    newChat()
    expect(runVerification.value).toBeNull()
    runVerification.value = { status: 'failed', files: [], repairs: 0 }
    route = () => json({ system: 'SYS', messages: [{ role: 'user', text: 'x', shown: 'x' }] })
    await loadChat('some')
    expect(runVerification.value).toBeNull()
  })
})

describe('approval gate', () => {
  const createTurn = { role: 'assistant' as const, text: '', calls: [{ id: 'c1', name: EDIT, input: { command: 'create', path: 'new.scad', file_text: 'cube(1);' } }], stop: 'tool_use', model: 'm' }
  const endTurn = { role: 'assistant' as const, text: 'ok', calls: [], stop: 'end_turn', model: 'm' }

  test('an approved batch shows real diffs and executes', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue(['new.scad'])
    vi.mocked(verifyFiles).mockResolvedValue([{ path: 'new.scad', status: 'passed', details: [] }])
    vi.mocked(callModel).mockResolvedValueOnce(createTurn).mockResolvedValueOnce(endTurn)
    const sent = send('make a new file')
    await vi.waitFor(() => expect(proposal.value).not.toBeNull())
    expect(proposal.value!.preview.edits?.files[0].created).toBe(true)
    expect(proposal.value!.preview.edits?.files[0].diff).toContain('+ cube(1);')
    answerProposal(proposal.value!.id, true)
    await sent
    expect(st.files.get('new.scad')).toBe('cube(1);')
    expect(runVerification.value?.status).toBe('passed')
  })

  test('approval rejects a batch when a file changed on disk while deciding', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue([])
    vi.mocked(callModel).mockResolvedValueOnce(createTurn).mockResolvedValueOnce(endTurn)
    const sent = send('make a new file')
    await vi.waitFor(() => expect(proposal.value).not.toBeNull())
    st.files.set('new.scad', 'cube(99);') // an outside writer creates it while the user decides
    answerProposal(proposal.value!.id, true)
    await sent
    const tool = messages.value.find(m => m.role === 'tool')
    expect(tool?.role === 'tool' && tool.results[0].isError).toBe(true)
    expect(tool?.role === 'tool' && tool.results[0].text).toContain('changed on disk')
    expect(st.files.get('new.scad')).toBe('cube(99);') // untouched by the agent
  })

  test('sequential edits to one file apply in order', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue(['a.scad'])
    vi.mocked(verifyFiles).mockResolvedValue([{ path: 'a.scad', status: 'passed', details: [] }])
    vi.mocked(callModel)
      .mockResolvedValueOnce({
        role: 'assistant', text: '', calls: [
          { id: 'c1', name: EDIT, input: { command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(20);' } },
          { id: 'c2', name: EDIT, input: { command: 'str_replace', path: 'a.scad', old_str: 'cube(20);', new_str: 'cube(30);' } },
        ], stop: 'tool_use', model: 'm',
      })
      .mockResolvedValueOnce(endTurn)
    await send('edit it twice')
    expect(st.files.get('a.scad')).toBe('cube(30);')
  })
})

describe('partial chat termination paths', () => {
  const endTurn = { role: 'assistant' as const, text: 'ok', calls: [], stop: 'end_turn', model: 'm' }

  test('a refusal ends the run unverified without running tools', async () => {
    vi.mocked(callModel).mockResolvedValueOnce({ role: 'assistant', text: 'I decline', calls: [], stop: 'refusal', model: 'm' })
    await send('do it')
    expect(chatError.value).toBe('The model declined this request.')
    expect(runVerification.value?.status).toBe('unverified')
    expect(messages.value.filter(m => m.role === 'tool')).toHaveLength(0)
  })

  test('a truncated reply with calls runs nothing and reports incomplete arguments', async () => {
    vi.mocked(callModel)
      .mockResolvedValueOnce({ role: 'assistant', text: '', calls: [{ id: 'c1', name: EDIT, input: { command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(11);' } }], stop: 'max_tokens', model: 'm' })
      .mockResolvedValueOnce(endTurn)
    await send('frobnicate')
    const tool = messages.value.find(m => m.role === 'tool')
    expect(tool?.role === 'tool' && tool.results[0].text).toContain('not run: the reply was cut off')
    expect(st.files.get('a.scad')).toBe('cube(10);') // nothing was applied
  })

  test('a truncated final reply sets the cut-off error and never passes', async () => {
    vi.mocked(callModel).mockResolvedValueOnce({ role: 'assistant', text: 'abc', calls: [], stop: 'max_tokens', model: 'm' })
    await send('hi')
    expect(chatError.value).toContain('cut off')
    expect(runVerification.value?.status).toBe('unverified')
  })

  test('hitting the step budget stops and never claims a pass', async () => {
    const viewTurn = { role: 'assistant' as const, text: '', calls: [{ id: 'v', name: EDIT, input: { command: 'view', path: 'a.scad' } }], stop: 'tool_use', model: 'm' }
    vi.mocked(callModel).mockResolvedValue(viewTurn)
    await send('loop')
    expect(callModel).toHaveBeenCalledTimes(30)
    expect(chatError.value).toContain('Stopped after 30 steps')
    expect(runVerification.value?.status).toBe('unverified')
  })
})

describe('per-call approved edit drift', () => {
  test('drift on a later approved call blocks the rest of the batch', async () => {
    const ev = deferred<unknown>()
    st.files.set('a.scad', 'AA')
    st.files.set('b.scad', 'BB')
    st.files.set('c.scad', 'CC')
    const end = { role: 'assistant' as const, text: 'ok', calls: [], stop: 'end_turn', model: 'm' }
    const turn = { role: 'assistant' as const, text: '', calls: [
      { id: 'c1', name: EDIT, input: { command: 'str_replace', path: 'a.scad', old_str: 'AA', new_str: 'A2' } },
      { id: 'c2', name: EDIT, input: { command: 'str_replace', path: 'b.scad', old_str: 'BB', new_str: 'B2' } },
      { id: 'c3', name: EDIT, input: { command: 'str_replace', path: 'c.scad', old_str: 'CC', new_str: 'C2' } },
    ], stop: 'tool_use', model: 'm' }
    st.evalNow = vi.fn(async () => ev.promise)
    vi.mocked(callModel).mockResolvedValueOnce(turn).mockResolvedValueOnce(end)
    const sent = send('edit three files')
    await vi.waitFor(() => expect(proposal.value).not.toBeNull())
    answerProposal(proposal.value!.id, true)
    // the first edit has landed and is waiting on its eval; drift B's buffer while it hangs
    await vi.waitFor(() => expect(st.files.get('a.scad')).toBe('A2'))
    st.files.set('b.scad', 'MUTATED')
    ev.resolve(evalResult(1))
    await sent
    expect(st.files.get('a.scad')).toBe('A2')
    expect(st.files.get('b.scad')).toBe('MUTATED') // never overwritten
    expect(st.files.get('c.scad')).toBe('CC') // rest of the batch blocked
    const tool = messages.value.filter(m => m.role === 'tool').at(-1)!
    const texts = tool.role === 'tool' ? tool.results.map(r => r.text) : []
    expect(texts[1]).toContain('this file changed in the editor')
    expect(texts[2]).toContain('not run: an earlier call')
  })

  test('a view between edits does not shift the per-call drift guard', async () => {
    const ev = deferred<unknown>()
    st.evalNow = vi.fn(async () => ev.promise)
    const end = { role: 'assistant' as const, text: 'ok', calls: [], stop: 'end_turn', model: 'm' }
    const turn = { role: 'assistant' as const, text: '', calls: [
      { id: 'c1', name: EDIT, input: { command: 'str_replace', path: 'a.scad', old_str: 'cube(10);', new_str: 'cube(20);' } },
      { id: 'v', name: EDIT, input: { command: 'view', path: 'a.scad' } },
      { id: 'c2', name: EDIT, input: { command: 'create', path: 'n.scad', file_text: 'cube(1);' } },
    ], stop: 'tool_use', model: 'm' }
    vi.mocked(callModel).mockResolvedValueOnce(turn).mockResolvedValueOnce(end)
    const sent = send('make a file')
    await vi.waitFor(() => expect(proposal.value).not.toBeNull())
    answerProposal(proposal.value!.id, true)
    // the first (slow) edit has landed and is waiting on its eval; n appears meanwhile — the
    // create (after a view) must still be blocked by its own guard, not a shifted index
    await vi.waitFor(() => expect(st.files.get('a.scad')).toBe('cube(20);'))
    st.files.set('n.scad', 'X')
    ev.resolve(evalResult(1))
    await sent
    expect(st.files.get('n.scad')).toBe('X') // create did not overwrite the drifted file
    const tool = messages.value.filter(m => m.role === 'tool').at(-1)!
    const texts = tool.role === 'tool' ? tool.results.map(r => r.text) : []
    expect(texts[0]).not.toContain('not run')
    expect(texts[2]).toContain('this file changed in the editor')
  })
})

describe('approved delegation', () => {
  test('a delegate+view batch is gated, approved and runs both', async () => {
    vi.mocked(changedPathsSinceRun).mockReturnValue([])
    const turn = { role: 'assistant' as const, text: '', calls: [
      { id: 'v', name: EDIT, input: { command: 'view', path: 'a.scad' } },
      { id: 'd', name: 'delegate', input: { task: 'split it', agents: 1 } },
    ], stop: 'tool_use', model: 'm' }
    vi.mocked(callModel)
      .mockResolvedValueOnce(turn)
      .mockResolvedValueOnce({ role: 'assistant', text: 'worker done', calls: [], stop: 'end_turn', model: 'm' }) // the sub-agent
      .mockResolvedValueOnce({ role: 'assistant', text: 'ok', calls: [], stop: 'end_turn', model: 'm' }) // orchestrator final
    const sent = send('delegate it')
    await vi.waitFor(() => expect(proposal.value).not.toBeNull())
    expect(proposal.value!.preview.delegation!.agents).toBe(1)
    answerProposal(proposal.value!.id, true)
    await sent
    const tool = messages.value.filter(m => m.role === 'tool').at(-1)!
    const results = tool.role === 'tool' ? tool.results : []
    expect(results.map(r => r.name)).toEqual(['edit_file', 'delegate'])
    expect(results[0].isError).toBeFalsy()
    expect(results[1].text).toContain('Delegated to 1 agent')
    expect(results[1].text).toContain('worker done')
  })
})
