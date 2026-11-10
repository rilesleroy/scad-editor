import { effect, signal } from '@preact/signals'
import { useEffect, useRef, useState } from 'preact/hooks'
import {
  answerProposal, chatError, chatId, chats, deleteChat, keys, lastEdit, loadChat, messages, model, modelList, modelListError,
  newChat, proposal, providerId, refreshChats, refreshKeys, refreshModels, running, saveKey, send, setModel, setProvider, stop,
  streaming, undoLast, working,
} from '../agent/chat'
import { DEFAULT_PREFS, loadPrefs, prefs, savePrefs, type Prefs } from '../agent/prefs'
import { inputTokens, tally, type Call, type Msg, type Result } from '../agent/llm'
import { KEYED, PROVIDERS, provider, type Provider } from '../agent/providers'
import { subAgents } from '../agent/harness'
import { voiceError } from '../agent/voice'
import { condensing, plan, stopVoice, voiceStatus } from '../agent/voice'
import { startCall, VoiceSettings } from './voice'
import { flash, project, projects } from './store'
import { track } from './usage'
import { shortK } from './util'

export function Agent() {
  const [settingsOpen, setSettingsOpen] = useState(false)
  const [draft, setDraft] = useState('')
  useEffect(() => { refreshKeys().then(refreshModels).catch(() => {}); refreshChats().catch(() => {}) }, [])
  useEffect(() => { if (prefs.value === null) loadPrefs() }, [])
  // a finished voice call hands its condensed plan to the composer so it joins the same thread
  effect(() => {
    if (plan.value !== null && voiceStatus.value === 'off') {
      const p = plan.value
      plan.value = null
      if (p) { setDraft(p); flash('voice plan ready — edit, then Send') }
    }
  })
  const p = provider(providerId.value)!
  const k = keys.value.find(x => x.id === p.id)
  const needsKey = p.needsKey && !k?.hasKey
  // a key that exists but is rejected (e.g. a stale one from the environment) also needs fixing
  const keyRejected = /401|403|api.?key|unauthori[sz]ed|authentication/i.test(`${modelListError.value ?? ''} ${chatError.value ?? ''}`)
  // surface settings automatically when a key is missing or rejected
  useEffect(() => { if (needsKey || keyRejected) setSettingsOpen(true) }, [needsKey, keyRejected])
  const talking = voiceStatus.value !== 'off'
  return (
    <div class="chat-pane">
      <header class="chat-head">
        <button onClick={newChat} disabled={running.value} title="start a new conversation">New</button>
        <span class="grow" />
        <button class={settingsOpen ? 'on' : ''} onClick={() => setSettingsOpen(!settingsOpen)} title="agent settings — model, keys, voice" aria-label="agent settings">⚙</button>
      </header>
      <History />
      {settingsOpen && (
        <div class="agent-settings">
          <label class="row">provider
            <select value={p.id} onChange={e => setProvider((e.target as HTMLSelectElement).value)}>
              {PROVIDERS.map(x => {
                const has = keys.value.find(y => y.id === x.id)?.hasKey
                return <option key={x.id} value={x.id}>{x.label}{x.needsKey && !has ? ' (no key)' : ''}</option>
              })}
            </select>
          </label>
          <label class="row">model
            <input list="models" key={p.id} defaultValue={model()} placeholder="pick or type a model id" onChange={e => setModel((e.target as HTMLInputElement).value.trim())} />
            <datalist id="models">{modelList.value.map(m => <option key={m} value={m} />)}</datalist>
          </label>
          {(needsKey || keyRejected)
            ? <KeyPanel p={p} rejected={keyRejected} compact />
            : <div class="row"><button class="link" onClick={() => { keysOpen.value = true }}>API keys…</button></div>}
          {modelListError.value && <div class="chat-note bad">couldn't list models: {modelListError.value}</div>}
          {projects.value.length > 0 && (
            <div class="row dim" title="pick the project in the top bar; a new conversation sees its files">
              project: {project.value ? `${project.value.name} (${project.value.dir}/)` : 'all files'}
            </div>
          )}
          <VoiceSettings open={false} />
          <Preferences />
        </div>
      )}
      <Messages />
      <Footer />
      {talking && <VoiceBar />}
      {condensing.value && <div class="chat-note dim">condensing the conversation into a plan…</div>}
      {proposal.value && (
        <div class="proposal">
          <span class="grow">{proposal.value.summary}</span>
          <button onClick={() => answerProposal(proposal.value!.id, true)}>Approve</button>
          <button onClick={() => answerProposal(proposal.value!.id, false)}>Deny</button>
        </div>
      )}
      <Composer disabled={needsKey} draft={draft} setDraft={setDraft} micActive={talking} />
    </div>
  )
}

const fail = (e: unknown) => { chatError.value = (e as Error).message }

function History() {
  const id = chatId.value
  const list = chats.value
  if (!list.length) return null
  return (
    <div class="chat-hist">
      <select value={id ?? ''} disabled={running.value} title="past conversations (saved automatically)"
        onChange={e => { const v = (e.target as HTMLSelectElement).value; if (v) loadChat(v).catch(fail); else newChat() }}>
        <option value="">{id ? '— new conversation —' : `history (${list.length})`}</option>
        {list.map(c => <option key={c.id} value={c.id}>{new Date(c.updated).toLocaleDateString()} · {c.title}</option>)}
      </select>
      {id && <button disabled={running.value} title="delete this conversation"
        onClick={() => { if (confirm('Delete this conversation? This cannot be undone.')) deleteChat(id).catch(fail) }}>Delete</button>}
    </div>
  )
}

function Footer() {
  const edit = lastEdit.value
  const t = tally(messages.value)
  const undo = () => {
    const names = [...edit!.keys()].join(', ')
    if (confirm(`Undo the agent's last changes to ${names}? Any edits you made to them since will be lost too.`))
      undoLast().then(() => flash(`reverted ${names}`)).catch(fail)
  }
  return (
    <>
      {edit && !running.value && (
        <div class="undo-bar">
          <span class="grow">agent changed {[...edit.keys()].join(', ')}</span>
          <button onClick={undo}>Undo</button>
        </div>
      )}
      {t.output > 0 && (
        <div class="meter" title={t.priced ? 'estimated from list prices; cache writes billed at 1.25× input' : 'no price on file for at least one model in this chat'}>
          {shortK(t.input)} in{t.cached ? ` (${shortK(t.cached)} cached)` : ''} · {shortK(t.output)} out{t.priced ? ` · ≈ $${t.dollars.toFixed(2)}` : ''}
        </div>
      )}
    </>
  )
}

/** Every key in one place: each chat provider and ElevenLabs, each with its own paste field. */
export const keysOpen = signal(false)

export function KeysDialog() {
  const box = useRef<HTMLDivElement>(null)
  // take focus so Escape reaches onKeyDown below when opened from the topbar or the palette
  useEffect(() => { void refreshKeys(); box.current?.focus() }, [])
  const close = () => { keysOpen.value = false }
  return (
    <div class="modal-bg" onClick={close} onKeyDown={e => { if (e.key === 'Escape') close() }}>
      <div class="quick keys-dialog" role="dialog" aria-label="API keys" tabIndex={-1} ref={box} onClick={e => e.stopPropagation()}>
        <div class="voice-head"><h3>API keys</h3><span class="grow" /><button onClick={close}>Close</button></div>
        <p class="dim small">Paste a key and press Enter or Save. Keys stay with the local server in <code>~/.config/scad-editor/keys.json</code> (owner-only); the page never sees them again.</p>
        {KEYED.map(x => <KeyPanel key={x.id} p={x} rejected={false} compact />)}
      </div>
    </div>
  )
}

export function KeyPanel({ p, rejected, compact }: { p: Provider; rejected: boolean; compact?: boolean }) {
  const [draft, setDraft] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const k = keys.value.find(x => x.id === p.id)
  const act = async (key: string) => {
    setBusy(true)
    setErr(null)
    try {
      await saveKey(p.id, key)
      setDraft('')
      // the old error would keep saying the new key was rejected
      if (p.kind === 'voice') voiceError.value = null
      else if (p.id === providerId.value) chatError.value = null
    } catch (e) { setErr((e as Error).message) } finally { setBusy(false) }
  }
  return (
    <div class="keys">
      {!p.needsKey ? (
        <div class="dim">{p.label} runs locally and needs no key. Start it with <code>ollama serve</code>.</div>
      ) : (
        <>
          <div>
            <b>{p.label}</b> key: {k?.hasKey
              ? <span class="ok">set {k.hint}{k.source === 'env' ? ` (from $${p.env})` : ''}</span>
              : <span class="bad">not set</span>}
            {k?.hasKey && rejected && <span class="bad"> · rejected by {p.label}, paste a new one</span>}
            {p.keyUrl && <a href={p.keyUrl} target="_blank" rel="noreferrer"> get one ↗</a>}
          </div>
          <form class="key-row" onSubmit={e => { e.preventDefault(); if (draft.trim()) void act(draft) }}>
            <input type="password" autocomplete="off" spellcheck={false} placeholder={`paste ${p.label} key`} aria-label={`${p.label} API key`} value={draft}
              onInput={e => setDraft((e.target as HTMLInputElement).value)} />
            <button type="submit" disabled={busy || !draft.trim()}>Save</button>
            {k?.source === 'pasted' && <button type="button" disabled={busy} onClick={() => { if (confirm(`Remove the saved ${p.label} key? The page can't show it again.`)) void act('') }}>Remove</button>}
          </form>
          {err && <div class="bad">{err}</div>}
          {!compact && <div class="dim small">Stored by the local server in <code>~/.config/scad-editor/keys.json</code> (owner-only). The browser never sees the key; requests go through the server. <button class="link" onClick={() => { keysOpen.value = true }}>All keys…</button></div>}
        </>
      )}
      {p.kind !== 'voice' && !compact && <button class="link" onClick={() => void refreshModels()}>refresh model list</button>}
    </div>
  )
}

function Preferences() {
  const [open, setOpen] = useState(false)
  const [draft, setDraft] = useState<Prefs>(() => prefs.value ? { ...prefs.value } : { ...DEFAULT_PREFS })
  // adopt freshly loaded prefs (e.g. first load or after save) into the draft
  useEffect(() => { if (prefs.value) setDraft({ ...prefs.value }) }, [prefs.value])
  const update = <K extends keyof Prefs>(section: K, patch: Partial<Prefs[K]>) =>
    setDraft(d => ({ ...d, [section]: { ...d[section], ...patch } }))
  const save = () => { savePrefs(draft); loadPrefs() }
  return (
    <div class="prefs">
      <button class="prefs-toggle link" onClick={() => setOpen(!open)} aria-expanded={open}>
        {open ? '▾' : '▸'} Preferences
      </button>
      {open && (
        <div class="prefs-body">
          <div class="prefs-group">naming</div>
          <label class="row">part prefix
            <input type="text" value={draft.naming.partPrefix} onInput={e => update('naming', { partPrefix: (e.target as HTMLInputElement).value })} />
          </label>
          <label class="row">model suffix
            <input type="text" value={draft.naming.modelSuffix} onInput={e => update('naming', { modelSuffix: (e.target as HTMLInputElement).value })} />
          </label>
          <label class="row">variable case
            <select value={draft.naming.variableCase} onChange={e => update('naming', { variableCase: (e.target as HTMLSelectElement).value as Prefs['naming']['variableCase'] })}>
              <option value="snake_case">snake_case</option>
              <option value="camelCase">camelCase</option>
            </select>
          </label>
          <div class="prefs-group">materials</div>
          <label class="row">default material
            <input type="text" value={draft.materials.defaultMaterial} onInput={e => update('materials', { defaultMaterial: (e.target as HTMLInputElement).value })} />
          </label>
          <label class="row">infill %
            <input type="number" value={draft.materials.infillPct} onInput={e => update('materials', { infillPct: Number((e.target as HTMLInputElement).value) })} />
          </label>
          <label class="row">tolerance mm
            <input type="number" step="0.01" value={draft.materials.toleranceMm} onInput={e => update('materials', { toleranceMm: Number((e.target as HTMLInputElement).value) })} />
          </label>
          <div class="prefs-group">export</div>
          <label class="row">default format
            <select value={draft.export.defaultFormat} onChange={e => update('export', { defaultFormat: (e.target as HTMLSelectElement).value as Prefs['export']['defaultFormat'] })}>
              <option value="stl">stl</option>
              <option value="3mf">3mf</option>
            </select>
          </label>
          <div class="prefs-buttons">
            <button onClick={save}>Save preferences</button>
            <button onClick={() => setDraft({ ...DEFAULT_PREFS })}>Reset</button>
          </div>
        </div>
      )}
    </div>
  )
}

function Messages() {
  const box = useRef<HTMLDivElement>(null)
  const pinned = useRef(true) // follow new output only while the user is at the bottom
  const list = messages.value
  const results = new Map<string, Result>()
  for (const m of list) if (m.role === 'tool') for (const r of m.results) results.set(r.id, r)
  useEffect(() => { const b = box.current; if (b && pinned.current) b.scrollTop = b.scrollHeight }, [list.length, streaming.value, running.value])
  return (
    <div class="messages" ref={box} onScroll={e => { const b = e.currentTarget; pinned.current = b.scrollHeight - b.scrollTop - b.clientHeight < 40 }}>
      {!list.length && (
        <div class="chat-note dim">
          Ask for a change to the open model, e.g. “add four M3 heat-set bosses to the lid corners”. The agent edits the file, sees the
          eval report, and can render or inspect the model. Select geometry first to point at it.
        </div>
      )}
      {list.map((m, i) => <MessageView key={i} m={m} results={results} />)}
      {running.value && (streaming.value ? <div class="msg assistant">{streaming.value}</div> : <Thinking what={working.value} />)}
      {chatError.value && <div class="chat-note bad">{chatError.value}</div>}
    </div>
  )
}

function MessageView({ m, results }: { m: Msg; results: Map<string, Result> }) {
  if (m.role === 'user') return <div class="msg user">{m.shown}</div>
  if (m.role === 'tool') return null
  return (
    <>
      {m.text && <div class="msg assistant">{m.text}</div>}
      {m.calls.map(c => <ToolCard key={c.id} call={c} result={results.get(c.id)} />)}
      {m.usage && <div class="usage">{m.model} · {inputTokens(m).toLocaleString()} in{m.usage.cacheRead ? ` (${m.usage.cacheRead.toLocaleString()} cached)` : ''} · {m.usage.output.toLocaleString()} out</div>}
    </>
  )
}

function summary(c: Call): string {
  const i = c.input as Record<string, unknown>
  if (c.name === 'edit_file') return `${i.command} ${i.path ?? ''}`
  if (c.name === 'render') return Array.isArray(i.views) ? (i.views as string[]).join(', ') : 'all views'
  if (c.name === 'inspect') return i.line ? `line ${i.line}` : 'whole model'
  return ''
}

function ToolCard({ call, result }: { call: Call; result?: Result }) {
  const [open, setOpen] = useState(false)
  const state = !result ? '…' : result.isError ? '✗' : '✓'
  return (
    <div class={`tool ${result?.isError ? 'bad' : ''}`}>
      <div class="tool-head" onClick={() => setOpen(!open)}>
        <span>{state}</span> <b>{call.name}</b> <span class="dim">{summary(call)}</span>
      </div>
      {result?.image && <img src={`data:image/png;base64,${result.image}`} alt="render" onClick={() => setOpen(!open)} />}
      {open && (
        <div class="tool-body">
          <pre>{JSON.stringify(call.input, null, 2)}</pre>
          {result && <pre>{result.text}</pre>}
        </div>
      )}
    </div>
  )
}

function Thinking({ what }: { what: string }) {
  const subs = subAgents.value
  return (
    <div class="thinking msg assistant">
      <span class="dots" aria-hidden="true"><i /><i /><i /></span>
      <span class="dim">
        {subs.length ? `delegating to ${subs.length} agents (${subs.filter(s => s.phase === 'running').length} working)…`
          : what ? `working — ${what}…` : 'thinking…'}
      </span>
      {subs.some(s => s.phase === 'running') && (
        <span class="dim subagents">{subs.map(s => <span key={s.label} class={s.phase}>{s.label}</span>)}</span>
      )}
    </div>
  )
}

function VoiceBar() {
  const status = voiceStatus.value
  return (
    <div class="voice-bar">
      <span class={`voice-dot ${status}`} aria-hidden="true" />
      <span class="small">{status === 'connecting' ? 'connecting…' : status === 'speaking' ? 'partner speaking' : 'listening'}</span>
      <span class="grow" />
      <button onClick={() => stopVoice(true)} disabled={status === 'connecting'}>End & make plan</button>
      <button onClick={() => stopVoice(false)}>Cancel</button>
    </div>
  )
}

function Composer({ disabled, draft, setDraft, micActive }: {
  disabled: boolean; draft: string; setDraft: (v: string) => void; micActive: boolean
}) {
  const submit = () => { if (draft.trim() && !running.value) { track('chat:message'); void send(draft); setDraft('') } }
  return (
    <div class="composer">
      <textarea
        placeholder={disabled ? 'add an API key above to start' : 'Message the CAD agent (Enter to send, Shift+Enter for a new line)'}
        disabled={disabled}
        value={draft}
        onInput={e => setDraft((e.target as HTMLTextAreaElement).value)}
        onKeyDown={e => { if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); submit() } }}
      />
      <button class="mic" title={micActive ? 'voice call in progress' : 'start a voice call'} disabled={micActive}
        onClick={() => { if (!micActive) startCall() }} aria-label="voice call">🎤</button>
      {running.value
        ? <button onClick={stop}>Stop</button>
        : <button onClick={submit} disabled={disabled || !draft.trim()}>Send</button>}
    </div>
  )
}

