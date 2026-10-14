import { useEffect, useRef, useState } from 'preact/hooks'
import {
  PROVIDERS, chatError, keys, messages, model, modelList, modelListError, newChat, providerId,
  refreshKeys, refreshModels, running, saveKey, send, setModel, setProvider, stop, streaming,
} from '../agent/chat'
import type { Call, Msg, Result } from '../agent/llm'
import { provider } from '../agent/providers'

export function Chat() {
  const [showKeys, setShowKeys] = useState(false)
  useEffect(() => { refreshKeys().then(refreshModels).catch(() => {}) }, [])
  const p = provider(providerId.value)!
  const k = keys.value.find(x => x.id === p.id)
  const needsKey = p.needsKey && !k?.hasKey
  // a key that exists but is rejected (e.g. a stale one from the environment) also needs fixing
  const keyRejected = /401|403|api.?key|unauthori[sz]ed|authentication/i.test(`${modelListError.value ?? ''} ${chatError.value ?? ''}`)
  return (
    <div class="chat-pane">
      <div class="chat-head">
        <select value={p.id} onChange={e => setProvider((e.target as HTMLSelectElement).value)} title="provider">
          {PROVIDERS.map(x => {
            const has = keys.value.find(y => y.id === x.id)?.hasKey
            return <option key={x.id} value={x.id}>{x.label}{x.needsKey && !has ? ' (no key)' : ''}</option>
          })}
        </select>
        {/* uncontrolled: a re-render mid-typing (model list arriving, run ending) must not reset it */}
        <input class="model" list="models" key={p.id} defaultValue={model()} placeholder="pick or type a model id" title="model"
          onChange={e => setModel((e.target as HTMLInputElement).value.trim())} />
        <datalist id="models">{modelList.value.map(m => <option key={m} value={m} />)}</datalist>
        <button class={showKeys || needsKey || keyRejected ? 'on' : ''} onClick={() => setShowKeys(!showKeys)} title="paste or remove an API key">Keys</button>
        <button onClick={newChat} disabled={running.value} title="start a new conversation">New</button>
      </div>
      {(showKeys || needsKey || keyRejected) && <KeyPanel rejected={keyRejected} />}
      {modelListError.value && <div class="chat-note bad">couldn't list models: {modelListError.value}</div>}
      <Messages />
      <Composer disabled={needsKey} />
    </div>
  )
}

function KeyPanel({ rejected }: { rejected: boolean }) {
  const [draft, setDraft] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const p = provider(providerId.value)!
  const k = keys.value.find(x => x.id === p.id)
  const act = async (key: string) => {
    setBusy(true)
    setErr(null)
    try { await saveKey(p.id, key); setDraft('') } catch (e) { setErr((e as Error).message) } finally { setBusy(false) }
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
            <input type="password" autocomplete="off" placeholder="paste API key" value={draft} onInput={e => setDraft((e.target as HTMLInputElement).value)} />
            <button type="submit" disabled={busy || !draft.trim()}>Save</button>
            {k?.source === 'pasted' && <button type="button" disabled={busy} onClick={() => act('')}>Remove</button>}
          </form>
          {err && <div class="bad">{err}</div>}
          <div class="dim small">Stored by the local dev server in <code>~/.config/scad-editor/keys.json</code> (owner-only). The browser never sees the key; requests go through the server.</div>
        </>
      )}
      <button class="link" onClick={() => void refreshModels()}>refresh model list</button>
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
      {running.value && (streaming.value ? <div class="msg assistant">{streaming.value}</div> : <div class="msg assistant dim">working…</div>)}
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
      {m.usage && <div class="usage">{m.model} · {m.usage.input.toLocaleString()} in{m.usage.cacheRead ? ` (${m.usage.cacheRead.toLocaleString()} cached)` : ''} · {m.usage.output.toLocaleString()} out</div>}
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

function Composer({ disabled }: { disabled: boolean }) {
  const [draft, setDraft] = useState('')
  const submit = () => { if (draft.trim() && !running.value) { void send(draft); setDraft('') } }
  return (
    <div class="composer">
      <textarea
        placeholder={disabled ? 'add an API key above to start' : 'Message the CAD agent (Enter to send, Shift+Enter for a new line)'}
        disabled={disabled}
        value={draft}
        onInput={e => setDraft((e.target as HTMLTextAreaElement).value)}
        onKeyDown={e => { if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); submit() } }}
      />
      {running.value
        ? <button onClick={stop}>Stop</button>
        : <button onClick={submit} disabled={disabled || !draft.trim()}>Send</button>}
    </div>
  )
}

