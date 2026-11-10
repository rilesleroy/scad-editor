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
}))
vi.mock('../src/ui/store', () => ({
  isModel: (p: string | null | undefined) => !!p && /\.scad$/i.test(p),
  active: st.active, result: st.result, fileText: (p: string) => st.files.get(p),
  boards: st.boards, schematics: st.schematics, dirty: { value: false }, open: () => {},
  files: { get value() { return [...st.files.keys(), ...st.boards.keys(), ...st.schematics.keys()].sort() } },
  scopedFiles: { get value() { return [...st.files.keys(), ...st.boards.keys(), ...st.schematics.keys()].sort() } },
  applyFile: async (p: string, next: string) => { st.files.set(p, next) },
  beginJournal: () => {}, endJournal: () => new Map(), revert: async () => {}, holdFileEvents: () => () => {},
  evalNow: () => st.evalNow?.() ?? Promise.resolve(st.result.value),
}))
vi.mock('../src/agent/prompt', () => ({ systemPrompt: () => 'SYS', ideContext: () => '' }))
vi.mock('../src/agent/llm', async orig => ({ ...(await orig<object>()), callModel: vi.fn() }))
vi.mock('@elevenlabs/client', () => ({ Conversation: { startSession: vi.fn() } }))

import { Conversation } from '@elevenlabs/client'
import { callModel, EDIT } from '../src/agent/llm'
import { chatId, deleteChat, loadChat, messages, running, send, stop } from '../src/agent/chat'
import { report, resetReports, runTool } from '../src/agent/tools'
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
    vi.mocked(callModel).mockResolvedValueOnce({ role: 'assistant', text: '', calls: [{ id: 'c', name: EDIT, input: { command: 'create', path: 'a.scad', file_text: 'cube(2);' } }], stop: 'tool_use', model: 'm' })
    const sent = send('edit it')
    await new Promise(res => setTimeout(res, 0))
    stop()
    await sent
    ev.resolve(r) // the edit finishes after the stop; its report never reached the agent
    await new Promise(res => setTimeout(res, 0))
    st.evalNow = null
    expect(report(r, true)).toContain('check ✓ one body')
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
