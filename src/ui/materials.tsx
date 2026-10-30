// Materials area: the render finishes material("id") assigns in code, each with a preview, the snippet
// to paste and the parts of the current model drawn in it (a click selects those instances).
import { useEffect, useMemo, useState } from 'preact/hooks'
import { FINISHES, FINISH_IDS } from '../analysis/materials'
import type { EvalResult } from '../kernel/run'
import { finishPreviews, instanceFinishes } from './pbr'
import { flash, highlight, shown } from './store'
import { track } from './usage'
import './materials.css'

/** finish → part name → instance ids drawn in it */
function usage(r: EvalResult | undefined) {
  const out = new Map<string, Map<string, Set<number>>>()
  if (!r) return out
  const fin = instanceFinishes(r.tree)
  for (const p of r.parts) {
    let prev = NaN
    for (const id of p.tri) {
      if (id === prev) continue // a primitive's triangles come in a run
      prev = id
      const f = fin.get(id) ?? p.material
      if (!f) continue
      let byPart = out.get(f), ids = byPart?.get(p.name)
      if (!byPart) out.set(f, byPart = new Map())
      if (!ids) byPart.set(p.name, ids = new Set())
      if (id >= 0) ids.add(id)
    }
  }
  return out
}

const copy = (s: string) =>
  // the clipboard API is missing outside secure contexts: that throws before any promise exists
  Promise.resolve().then(() => navigator.clipboard.writeText(s)).then(() => flash(`Copied ${s}`), () => flash('Copying was blocked by the browser'))

export function MaterialsArea() {
  // drawn after the first paint: compiling the physical shaders takes a moment
  const [shots, setShots] = useState<Record<string, string | null>>({})
  useEffect(() => setShots(finishPreviews()), [])
  const r = shown.value?.result
  const used = useMemo(() => usage(r), [r])
  return (
    <div class="mats">
      <p class="dim small mats-intro">Wrap geometry in <code>material("id")</code> or give a part one, <code>part("lid", "Teal", "plastic")</code>. The 3D view's PBR look draws them; a colour tints the finish, and Analysis starts from its closest physical material.</p>
      {FINISH_IDS.map(id => {
        const f = FINISHES[id], snip = `material("${id}")`, parts = [...(used.get(id) ?? [])]
        return (
          <section key={id} class="mat-card">
            {shots[id] ? <img class="mat-shot" src={shots[id]!} alt="" /> : <div class="mat-shot mat-swatch" style={{ background: f.color, opacity: f.opacity < 1 ? 0.6 : 1 }} />}
            <div class="mat-body">
              <div class="mat-head"><b>{f.label}</b> <span class="mono dim">{id}</span></div>
              <div class="dim small">{f.note}</div>
              <div class="mat-snip"><code>{snip}</code><button title={`copy ${snip} to the clipboard`} aria-label={`copy ${snip}`} onClick={() => { copy(snip); track('materials:copy') }}>copy</button></div>
              <div class="mat-used small">
                {parts.length
                  ? parts.map(([name, ids]) => <button key={name} class="mat-part" title={`select ${ids.size} instance${ids.size === 1 ? '' : 's'} in ${name}`} onClick={() => { highlight.value = [...ids] }}>{name}</button>)
                  : <span class="dim">not used in this model</span>}
              </div>
            </div>
          </section>
        )
      })}
    </div>
  )
}
