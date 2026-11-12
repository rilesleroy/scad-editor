// BOM area: the model on screen as printed parts, bought vitamins and boards, joined with parts/catalog.csv.
import { useEffect, useMemo, useState } from 'preact/hooks'
import { bomCsv, partsBom, shoppingList, usedIn } from '../analysis/bom'
import { MATERIALS } from '../analysis/materials'
import { active, CATALOG, catalog, flash, highlight, loadCatalog, partInstances, shown } from './store'
import { track } from './usage'
import { activateOnKey, download } from './util'

const f = (x: number | null, d = 2) => (x === null ? '' : x.toFixed(d))

export function BomArea() {
  const r = shown.value?.result
  const [open, setOpen] = useState<Set<string>>(new Set())
  useEffect(() => { if (!catalog.value) void loadCatalog() }, [])
  const b = useMemo(() => r && partsBom(r.parts, catalog.value ?? undefined), [r, catalog.value])
  if (!r || !b) return <div class="empty">No geometry yet.</div>
  const base = (active.value ?? 'model').split('/').pop()!.replace(/\.scad$/i, '')
  // reuses the Outliner's click-to-highlight: every instance of these part paths
  const select = (paths: string[]) => { highlight.value = paths.flatMap(p => partInstances(r.tree, p)) }
  // a bought item or board lives at each of its enclosing part paths ('' = top level)
  const pathsOf = (id: string, where: string[]) => where.map(w => (w ? `${w}/${id}` : id))
  const pick = (paths: string[]) => () => select(paths)
  const run = (what: string, f: () => unknown) => async () => {
    track(`bom:${what}`)
    try { await f() } catch (e) { flash((e as Error).message) }
  }
  const t = b.totals
  return (
    <div class="tab-body analysis-body bom">
      <div class="analysis-row">
        <button onClick={run('csv', () => download(`${base}_bom.csv`, new Blob([bomCsv(b)], { type: 'text/csv' })))}>CSV</button>
        <button title="shortages (or the whole quantity when on hand is unknown), by supplier"
          onClick={run('shopping', () => { const s = shoppingList(b); if (!s) return flash('nothing to buy'); download(`${base}_shopping.txt`, new Blob([s], { type: 'text/plain' })) })}>Shopping list</button>
        <span class="grow" />
        <button class="icon" title={`re-read ${CATALOG}`} aria-label="reload catalog" onClick={run('reload', loadCatalog)}>↻</button>
      </div>
      {catalog.value?.size === 0 && <div class="dim small">No {CATALOG} found: prices and stock are blank.</div>}
      <div class="analysis-section">
        <h4>Printed</h4>
        <table class="grid-table">
          <thead><tr><th>part</th><th>material</th><th>qty</th><th>volume cm³</th><th>mass g</th><th title="volume × density × part(infill=), walls not modeled apart (~10 %)">filament g</th></tr></thead>
          <tbody>
            {b.printed.map(p => (
              <tr key={p.path} class="clickable" title="highlight" tabIndex={0} onClick={pick([p.path])} onKeyDown={activateOnKey(pick([p.path]))}>
                <td class="mono">{p.path}</td><td>{MATERIALS[p.material]?.label ?? p.material}</td><td>{p.qty}</td>
                <td>{f(p.volume / 1000)}</td><td>{f(p.mass, 1)}</td><td>{f(p.filament, 1)}</td>
              </tr>
            ))}
          </tbody>
        </table>
        <h4>Bought</h4>
        {!b.bought.length ? <div class="dim">No vitamins. Wrap bought parts in <code>vitamin("M3x10 SHCS")</code>.</div> : (
          <table class="grid-table">
            <thead><tr><th>vitamin</th><th>qty</th><th>where used</th><th title="vitamin(mass =), else the catalog's mass_g; blank: unweighed, left out of the totals">mass g</th><th>unit</th><th>total</th><th>on hand</th><th>short</th></tr></thead>
            <tbody>
              {b.bought.map(v => (
                <tr key={v.id} class="clickable" tabIndex={0} title={[v.name, v.supplier || v.source, v.url].filter(Boolean).join('\n') || 'not in the catalog'}
                  onClick={pick(pathsOf(v.id, v.where))} onKeyDown={activateOnKey(pick(pathsOf(v.id, v.where)))}>
                  <td class="mono">{v.id}</td><td>{v.qty}</td><td class="mono dim">{v.where.map(usedIn).join(', ')}</td>
                  <td>{f(v.mass, 1)}</td><td>{f(v.unitPrice)}</td><td>{f(v.total)}</td><td>{f(v.onHand, 0)}</td>
                  <td class={v.short ? 'bad' : ''}>{v.short ? v.short : ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        {b.boards.length > 0 && <>
          <h4>Boards</h4>
          <table class="grid-table">
            <thead><tr><th>board</th><th>qty</th><th>where used</th><th>area cm²</th><th title="FR-4 area × thickness plus an allowance per component, or the catalog's mass_g">mass g</th><th>unit</th><th>total</th><th>on hand</th><th>short</th></tr></thead>
            <tbody>
              {b.boards.flatMap(d => {
                const shut = !open.has(d.id)
                const go = () => {
                  select(pathsOf(d.id, d.where))
                  setOpen(o => { const n = new Set(o); if (shut) n.add(d.id); else n.delete(d.id); return n })
                }
                return [
                  <tr key={d.id} class="clickable" title={`${d.file}\nclick: highlight and show its parts`} tabIndex={0} onClick={go} onKeyDown={activateOnKey(go)}>
                    <td class="mono">{shut ? '▸' : '▾'} {d.id}</td><td>{d.qty}</td><td class="mono dim">{d.where.map(usedIn).join(', ')}</td>
                    <td>{f(d.area / 100)}</td><td>{f(d.mass, 1)}</td><td>{f(d.unitPrice)}</td><td>{f(d.total)}</td><td>{f(d.onHand, 0)}</td>
                    <td class={d.short ? 'bad' : ''}>{d.short ? d.short : ''}</td>
                  </tr>,
                  ...(shut ? [] : d.lines.map(l => (
                    <tr key={`${d.id}:${l.refs[0]}`} class="dim small">
                      <td class="mono">  {l.refs.join(' ')}</td><td>{l.qty}</td><td colSpan={7}>{l.value} · {l.footprint}</td>
                    </tr>
                  ))),
                ]
              })}
            </tbody>
          </table>
        </>}
        <h4>Totals</h4>
        <div>cost <b>{f(t.cost)}</b>{t.unpriced > 0 && <span class="dim"> (+{t.unpriced} unpriced)</span>} · mass <b>{f(t.mass, 1)} g</b>{t.unweighed > 0 && <span class="dim"> (+{t.unweighed} unweighed)</span>} · {t.toPrint} to print · {t.toBuy} to buy</div>
      </div>
    </div>
  )
}
