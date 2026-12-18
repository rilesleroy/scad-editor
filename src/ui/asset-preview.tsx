// Read-only asset preview (worker E): a minimal modal that fetches one file only after it is
// opened, then renders text (escaped), raster images (Blob URL), SVG (escaped text + download),
// or metadata + download for PDF/3MF. Never injects HTML/SVG and never writes files.
import { signal } from '@preact/signals'
import type { VNode } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { download } from './util'
import './asset-preview.css'

const previewPath = signal<string | null>(null)

/** Open the preview modal for `path` (asset allowlist per shared contract). */
export function openAssetPreview(path: string) { previewPath.value = path }

const EXT = /\.([a-z0-9]+)$/i
const IMG = new Set(['png', 'jpg', 'jpeg', 'gif', 'webp'])
const TEXT = new Set(['md', 'txt', 'csv', 'kicad_pro'])
const BIN = new Set(['pdf', '3mf'])
const MIME: Record<string, string> = {
  md: 'text/markdown', txt: 'text/plain', csv: 'text/csv', kicad_pro: 'application/json',
  png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp',
  svg: 'image/svg+xml', pdf: 'application/pdf', '3mf': 'model/3mf',
}
type Kind = 'image' | 'text' | 'svg' | 'binary' | 'unknown'

export function AssetPreview(): VNode | null {
  const path = previewPath.value
  if (!path) return null
  return <AssetModal key={path} path={path} />
}

function fmtSize(n: number): string {
  if (n < 1024) return `${n} B`
  if (n < 1048576) return `${(n / 1024).toFixed(1)} KB`
  return `${(n / 1048576).toFixed(2)} MB`
}

function AssetModal({ path }: { path: string }) {
  const name = path.split('/').pop() || path
  const ext = (EXT.exec(name)?.[1] ?? '').toLowerCase()
  const kind: Kind = IMG.has(ext) ? 'image' : ext === 'svg' ? 'svg' : TEXT.has(ext) ? 'text' : BIN.has(ext) ? 'binary' : 'unknown'

  const [loading, setLoading] = useState(kind !== 'unknown')
  const [error, setError] = useState<string | null>(kind === 'unknown' ? `“${name}” is not a previewable file type here.` : null)
  const [text, setText] = useState('')
  const [imgUrl, setImgUrl] = useState<string | null>(null)
  const [blob, setBlob] = useState<Blob | null>(null)
  const [size, setSize] = useState(0)

  useEffect(() => {
    if (kind === 'unknown') return
    const ctl = new AbortController()
    let url: string | null = null
    ;(async () => {
      try {
        const r = await fetch(`/api/file?path=${encodeURIComponent(path)}`, { signal: ctl.signal })
        if (!r.ok) throw new Error(await r.text())
        const b = await r.blob()
        if (ctl.signal.aborted) return
        setBlob(b)
        setSize(b.size)
        if (kind === 'image') {
          url = URL.createObjectURL(b)
          setImgUrl(url)
        } else {
          setText(await b.text())
        }
      } catch (e) {
        if ((e as Error).name !== 'AbortError') setError((e as Error).message || 'Could not load this file.')
      } finally {
        if (!ctl.signal.aborted) setLoading(false)
      }
    })()
    return () => {
      ctl.abort()
      if (url) URL.revokeObjectURL(url)
    }
  }, [path, kind])

  const box = useRef<HTMLDivElement>(null)
  const close = () => { previewPath.value = null }
  useEffect(() => {
    const prev = document.activeElement as HTMLElement | null
    box.current?.focus()
    return () => { prev?.focus?.() }
  }, [])
  // aria-modal dialog: keep Tab inside the dialog (so focus can't escape into the app behind it,
  // where the view/shell shortcuts would start firing), wrapping at the first/last control.
  const onKeyDown = (e: KeyboardEvent) => {
    if (e.key === 'Escape') { e.stopPropagation(); close(); return }
    if (e.key !== 'Tab') return
    const el = box.current
    if (!el) return
    const visible = (n: HTMLElement) => !!(n.offsetWidth || n.offsetHeight || n.getClientRects().length)
    const focusables = [...el.querySelectorAll<HTMLElement>('button:not(:disabled), input:not(:disabled), select:not(:disabled), textarea:not(:disabled), a[href], [tabindex]:not([tabindex="-1"])')]
      .filter(visible)
    if (!focusables.length) return
    const first = focusables[0]
    const last = focusables[focusables.length - 1]
    const active = document.activeElement
    if (active === el) {
      // focus sits on the dialog container (no autoFocus control): start the cycle at the first
      // control; Shift+Tab wraps to the last
      ;(e.shiftKey ? last : first).focus()
      e.preventDefault()
      return
    }
    if (e.shiftKey && active === first) { last.focus(); e.preventDefault() }
    else if (!e.shiftKey && active === last) { first.focus(); e.preventDefault() }
  }
  const doDownload = () => { if (blob) download(name, blob) }

  return (
    <div class="modal-bg asset-bg" onClick={close} onKeyDown={onKeyDown}>
      <div class="asset-dialog" role="dialog" aria-modal="true" aria-label={`Preview ${name}`} tabIndex={-1} ref={box} onClick={e => e.stopPropagation()}>
        <div class="pj-dialog-head">
          <h3 class="asset-name" title={path}>{name}</h3>
          <span class="dim asset-path">{path}</span>
          <span class="grow" />
          <button class="pj-x" title="Close (Esc)" aria-label="Close preview" onClick={close}>✕</button>
        </div>
        <div class="asset-body">
          {error
            ? <div class="asset-error" role="alert">{error}</div>
            : loading
              ? <div class="asset-loading">Loading…</div>
              : kind === 'image' && imgUrl
                ? <img class="asset-img" src={imgUrl} alt={name} />
                : kind === 'svg' || kind === 'text'
                  ? <pre class="asset-text" tabIndex={0}>{text}</pre>
                  : (
                    <div class="asset-info">
                      <div>Type <b>{ext.toUpperCase()}</b></div>
                      <div>Size <b>{fmtSize(size)}</b></div>
                      <div class="dim">This format opens in an external application. Download saves it exactly as stored.</div>
                    </div>
                  )}
        </div>
        <div class="pj-dialog-foot">
          {blob && kind !== 'unknown' && <button onClick={doDownload}>Download</button>}
          <button class="primary" onClick={close}>Close</button>
        </div>
      </div>
    </div>
  )
}
