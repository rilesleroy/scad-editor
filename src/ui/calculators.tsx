// Calculators area: the electronics calculators of calc.ts, one at a time, picked from a list you
// can filter. Inputs take engineering notation and units ("4k7", "20 mA", "10 mil"); results update
// as you type. Each calculator's inputs are remembered in this browser.
import { useState } from 'preact/hooks'
import {
  batteryLife, designDivider, divider, eng, eSeries, lc, ledResistor, linearReg, ohm, parseLength, parseQty, RATINGS, rc, rl, trace, traceWidth, via, type Series,
} from '../electronics/calc'
import { flash } from './store'
import { track } from './usage'
import './calculators.css'

type Field = {
  key: string
  label: string
  /** the example value a fresh calculator starts with */
  def: string
  /** shown beside the input; a bare number is in this unit, and typing it after the number is fine.
   *  'mm' makes it a length, which also reads mil, µm and in. */
  unit?: string
  /** may stay empty */
  opt?: boolean
  choices?: string[]
}
type Row = [label: string, value: string, kind?: 'main' | 'warn']
type Calc = { id: string; label: string; tags: string; fields: Field[]; note: string; run: (n: Record<string, number>, c: Record<string, string>) => Row[] }

const series = (def: string): Field => ({ key: 'series', label: 'Series', def, choices: ['E6', 'E12', 'E24', 'E48', 'E96', 'E192'] })
const temp = (key: string, label: string, def: string): Field => ({ key, label, def, unit: '°C' })
const COPPER: Field[] = [
  { key: 'oz', label: 'Copper', def: '1', unit: 'oz', choices: ['0.5', '1', '2', '3'] },
  temp('rise', 'Temperature rise', '10 °C'),
  { key: 'layer', label: 'Layer', def: 'outer', choices: ['outer', 'inner'] },
  { key: 'length', label: 'Length', def: '50 mm', unit: 'mm' },
  temp('ambient', 'Ambient', '25 °C'),
]
const copper = (n: Record<string, number>, c: Record<string, string>) => ({ oz: +c.oz, rise: n.rise, internal: c.layer === 'inner', length: n.length, ambient: n.ambient })
const IPC = 'IPC-2221: I = k·ΔT^0.44·A^0.725 with A in mil², k = 0.048 on outer and 0.024 on inner layers; 1 oz = 35 µm. '
  + 'Conservative for wide tracks and tracks near planes (IPC-2152 is finer). Resistance: copper 1.72e-8 Ω·m at 20 °C, +0.393 %/°C, taken at the trace temperature.'

const sig = (x: number) => String(+x.toPrecision(3))
const pct = (x: number, d = 2) => `${x > 0 ? '+' : ''}${x.toFixed(d)} %`
const mm = (x: number) => `${x.toFixed(3)} mm (${(x / 0.0254).toFixed(1)} mil)`
const deg = (x: number) => `${x.toFixed(1)} °C`
const RATING = ['1/16 W', '1/10 W', '1/8 W', '1/4 W', '1/2 W', '1 W']
const span = (h: number) => (h < 48 ? `${sig(h)} h` : h < 24 * 730 ? `${sig(h / 24)} days` : `${sig(h / 24 / 365.25)} years`)

/** Every calculator, in the order the picker lists them. */
export const CALCS: Calc[] = [
  {
    id: 'ohm', label: "Ohm's law", tags: 'voltage current resistance power watts',
    fields: [
      { key: 'V', label: 'Voltage', def: '5 V', unit: 'V', opt: true },
      { key: 'I', label: 'Current', def: '', unit: 'A', opt: true },
      { key: 'R', label: 'Resistance', def: '1 kΩ', unit: 'Ω', opt: true },
      { key: 'P', label: 'Power', def: '', unit: 'W', opt: true },
    ],
    note: 'V = I·R and P = V·I = I²·R = V²/R. Fill in any two and leave the other two empty.',
    run: n => {
      const r = ohm(n), solved = (k: string) => (n[k] === undefined ? 'main' as const : undefined)
      return [['Voltage', eng(r.V, 'V', 4), solved('V')], ['Current', eng(r.I, 'A', 4), solved('I')], ['Resistance', eng(r.R, 'Ω', 4), solved('R')], ['Power', eng(r.P, 'W', 4), solved('P')]]
    },
  },
  {
    id: 'divider', label: 'Voltage divider', tags: 'resistor ratio thevenin output',
    fields: [
      { key: 'vin', label: 'Vin', def: '5 V', unit: 'V' },
      { key: 'r1', label: 'R1 (Vin → out)', def: '10 kΩ', unit: 'Ω' },
      { key: 'r2', label: 'R2 (out → GND)', def: '20 kΩ', unit: 'Ω' },
    ],
    note: 'Vout = Vin·R2 / (R1 + R2) with no load. The output acts as a source with R1 ∥ R2 (Thevenin) in series: a load well above that barely moves Vout.',
    run: n => {
      const d = divider(n.vin, n.r1, n.r2)
      return [['Vout', eng(d.vout, 'V', 4), 'main'], ['Ratio', (n.r2 / (n.r1 + n.r2)).toFixed(4)], ['Current', eng(d.current, 'A')], ['Power', eng(d.current * n.vin, 'W')], ['Thevenin R', eng(d.rth, 'Ω')]]
    },
  },
  {
    id: 'divider-design', label: 'Divider design', tags: 'resistor pair ratio feedback pick choose e-series',
    fields: [
      { key: 'vin', label: 'Vin', def: '5 V', unit: 'V' },
      { key: 'vout', label: 'Target Vout', def: '3.3 V', unit: 'V' },
      series('E24'),
      { key: 'imax', label: 'Max current', def: '', unit: 'A', opt: true },
      { key: 'total', label: 'Total R', def: '', unit: 'Ω', opt: true },
    ],
    note: 'Tries every R1/R2 pair of the series for the closest Vout, with R1 + R2 within a decade around the total (10 kΩ if not given) and at least Vin / max current. Resistor tolerance comes on top of the error shown.',
    run: (n, c) => {
      const d = designDivider(n.vin, n.vout, c.series as Series, { maxCurrent: n.imax, total: n.total })
      return [['R1 (Vin → out)', eng(d.r1, 'Ω'), 'main'], ['R2 (out → GND)', eng(d.r2, 'Ω'), 'main'], ['Vout', eng(d.vout, 'V', 4)], ['Error', pct(d.error, 3)],
        ['Current', eng(d.current, 'A')], ['Total', eng(d.total, 'Ω')]]
    },
  },
  {
    id: 'led', label: 'LED resistor', tags: 'diode series current limiting',
    fields: [
      { key: 'vs', label: 'Supply', def: '5 V', unit: 'V' },
      { key: 'vf', label: 'Forward voltage', def: '2 V', unit: 'V' },
      { key: 'i', label: 'Current', def: '20 mA', unit: 'A' },
      { key: 'n', label: 'LEDs in series', def: '1' },
      series('E12'),
    ],
    note: 'R = (Vsupply − n·Vf) / If, rounded up to the series so the current stays at or under If. The rating doubles the dissipation for margin. Vf spreads between parts and falls as they warm: take the datasheet value at your current.',
    run: (n, c) => {
      const r = ledResistor(n.vs, n.vf, n.i, n.n, c.series as Series)
      return [['Exact R', eng(r.exact, 'Ω', 4)], [`${c.series} R`, eng(r.r, 'Ω'), 'main'], ['Actual current', eng(r.current, 'A')], ['Resistor power', eng(r.power, 'W')],
        r.rating === null ? ['Rating', 'over 1 W: use a power resistor or a current driver', 'warn'] : ['Rating', RATING[RATINGS.indexOf(r.rating)], 'main'],
        ['LED power', eng(r.ledPower, 'W')]]
    },
  },
  {
    id: 'rc', label: 'RC filter', tags: 'time constant tau cutoff corner low-pass high-pass rise',
    fields: [{ key: 'r', label: 'R', def: '10 kΩ', unit: 'Ω' }, { key: 'c', label: 'C', def: '100 nF', unit: 'F' }],
    note: 'τ = R·C, fc = 1 / (2π·R·C) (−3 dB, first order, low- or high-pass), 10–90 % rise time = 2.2·τ; a step settles to 1 % in 4.6·τ.',
    run: n => {
      const r = rc(n.r, n.c)
      return [['Time constant τ', eng(r.tau, 's'), 'main'], ['Cutoff fc', eng(r.fc, 'Hz'), 'main'], ['Rise time 10–90 %', eng(r.rise, 's')], ['Settles to 1 %', eng(Math.log(100) * r.tau, 's')]]
    },
  },
  {
    id: 'rl', label: 'RL filter', tags: 'time constant tau inductor cutoff corner rise',
    fields: [{ key: 'r', label: 'R', def: '10 Ω', unit: 'Ω' }, { key: 'l', label: 'L', def: '100 µH', unit: 'H' }],
    note: 'τ = L / R, fc = R / (2π·L) (−3 dB, first order), 10–90 % rise time = 2.2·τ. Include the inductor\'s own DC resistance in R.',
    run: n => {
      const r = rl(n.r, n.l)
      return [['Time constant τ', eng(r.tau, 's'), 'main'], ['Cutoff fc', eng(r.fc, 'Hz'), 'main'], ['Rise time 10–90 %', eng(r.rise, 's')]]
    },
  },
  {
    id: 'lc', label: 'LC / RLC resonance', tags: 'tank resonant frequency q factor impedance bandwidth damping',
    fields: [{ key: 'l', label: 'L', def: '10 µH', unit: 'H' }, { key: 'c', label: 'C', def: '100 nF', unit: 'F' }, { key: 'r', label: 'Series R', def: '', unit: 'Ω', opt: true }],
    note: 'f0 = 1 / (2π·√(L·C)), Z0 = √(L/C). With a series R: Q = Z0 / R, bandwidth = f0 / Q and damping ζ = 1 / 2Q (it rings below 1).',
    run: n => {
      const r = lc(n.l, n.c, n.r)
      const rows: Row[] = [['Resonance f0', eng(r.f0, 'Hz'), 'main'], ['Impedance Z0', eng(r.z0, 'Ω')]]
      if ('q' in r) rows.push(['Q', sig(r.q), 'main'], ['Bandwidth', eng(r.bandwidth, 'Hz')], ['Damping ζ', sig(r.zeta)])
      return rows
    },
  },
  {
    id: 'eseries', label: 'E-series values', tags: 'preferred standard resistor capacitor nearest tolerance e6 e12 e24 e48 e96 e192',
    fields: [{ key: 'value', label: 'Value', def: '4.8k' }, series('E24')],
    note: 'IEC 60063 preferred numbers. E6–E24 parts are usually ±20/10/5 %, E48–E192 ±2/1/0.5 %. Nearest is by ratio, the way tolerances spread.',
    run: (n, c) => {
      const e = eSeries(n.value, c.series as Series), t = e.tolerance / 100
      return [['Nearest', `${eng(e.nearest)} (${pct(e.error)})`, 'main'], ['Next up', eng(e.up)], ['Next down', eng(e.down)],
        [`Nearest ±${e.tolerance} %`, `${eng(e.nearest * (1 - t))} … ${eng(e.nearest * (1 + t))}`]]
    },
  },
  {
    id: 'trace-width', label: 'Trace width (IPC-2221)', tags: 'pcb track current copper ampacity',
    fields: [{ key: 'current', label: 'Current', def: '1 A', unit: 'A' }, ...COPPER],
    note: IPC,
    run: (n, c) => {
      const t = traceWidth(n.current, copper(n, c))
      return [['Minimum width', mm(t.width), 'main'], ['Resistance', eng(t.resistance, 'Ω')], ['Voltage drop', eng(t.drop, 'V')], ['Power', eng(t.power, 'W')], ['Trace temperature', deg(t.temp)]]
    },
  },
  {
    id: 'trace-current', label: 'Trace current (IPC-2221)', tags: 'pcb track width ampacity resistance drop',
    fields: [{ key: 'width', label: 'Width', def: '0.25 mm', unit: 'mm' }, ...COPPER, { key: 'current', label: 'Load current', def: '', unit: 'A', opt: true }],
    note: `${IPC} The drop, loss and temperature are at the load current if given, else at the maximum.`,
    run: (n, c) => {
      const t = trace(n.width, { ...copper(n, c), current: n.current })
      return [['Max current', eng(t.maxCurrent, 'A'), 'main'], ['Resistance', eng(t.resistance, 'Ω')], [`Drop at ${eng(t.current, 'A')}`, eng(t.drop, 'V')], ['Power', eng(t.power, 'W')],
        ['Temperature rise', deg(t.rise), t.current > t.maxCurrent * (1 + 1e-9) ? 'warn' : undefined]]
    },
  },
  {
    id: 'via', label: 'Via current', tags: 'pcb barrel plating drill hole ampacity resistance',
    fields: [
      { key: 'drill', label: 'Hole (finished)', def: '0.3 mm', unit: 'mm' },
      { key: 'plating', label: 'Plating', def: '25 µm', unit: 'mm' },
      { key: 'length', label: 'Board thickness', def: '1.6 mm', unit: 'mm' },
      temp('rise', 'Temperature rise', '10 °C'),
      temp('ambient', 'Ambient', '25 °C'),
      { key: 'current', label: 'Current', def: '', unit: 'A', opt: true },
    ],
    note: 'The barrel is a copper tube: area = π·t·(d + t) for a finished hole d (as KiCad\'s via drill and fab drill files mean it) plated t thick, rated with IPC-2221\'s outer-layer formula. '
      + 'That is the usual practice and conservative, since vias are short and sunk into their pads. Fabs plate about 20–25 µm.',
    run: n => {
      const v = via(n.drill, n)
      const rows: Row[] = [['Max current', eng(v.maxCurrent, 'A'), 'main'], ['Barrel area', `${v.area.toFixed(4)} mm² (${(v.area / 0.0254 ** 2).toFixed(1)} mil²)`], ['Resistance', eng(v.resistance, 'Ω')]]
      if (v.count !== undefined) rows.push(['Vias for the current', String(v.count), 'main'])
      return rows
    },
  },
  {
    id: 'ldo', label: 'Linear regulator', tags: 'ldo thermal heat dissipation junction temperature efficiency theta ams1117 7805',
    fields: [
      { key: 'vin', label: 'Vin', def: '5 V', unit: 'V' },
      { key: 'vout', label: 'Vout', def: '3.3 V', unit: 'V' },
      { key: 'iout', label: 'Load current', def: '500 mA', unit: 'A' },
      { key: 'iq', label: 'Quiescent current', def: '5 mA', unit: 'A', opt: true },
      { key: 'theta', label: 'θJA', def: '90 °C/W', unit: '°C/W' },
      temp('ambient', 'Ambient', '25 °C'),
      temp('tjmax', 'Max junction', '125 °C'),
      { key: 'dropout', label: 'Dropout', def: '', unit: 'V', opt: true },
    ],
    note: 'P = (Vin − Vout)·Iout + Vin·Iq and Tj = Tambient + P·θJA. θJA depends on the copper around the package; the datasheet figure is for its test board (SOT-223 is ~60–110 °C/W). Efficiency can\'t beat Vout / Vin: the rest is heat.',
    run: n => {
      const r = linearReg(n.vin, n.vout, n.iout, { iq: n.iq, thetaJA: n.theta, ambient: n.ambient, tjMax: n.tjmax, dropout: n.dropout })
      const rows: Row[] = [['Dissipation', eng(r.power, 'W'), 'main'], ['Junction temperature', deg(r.tj), r.tj > n.tjmax ? 'warn' : 'main'], ['Efficiency', `${(r.efficiency * 100).toFixed(1)} %`], ['Max load current', eng(r.maxCurrent, 'A')]]
      if (r.headroom !== undefined) rows.push(['Headroom over dropout', r.headroom < 0 ? `${eng(r.headroom, 'V')}: out of regulation` : eng(r.headroom, 'V'), r.headroom < 0 ? 'warn' : undefined])
      return rows
    },
  },
  {
    id: 'battery', label: 'Battery life', tags: 'runtime capacity mah drain sleep',
    fields: [
      { key: 'cap', label: 'Capacity', def: '2000 mAh', unit: 'Ah' },
      { key: 'i', label: 'Average current', def: '10 mA', unit: 'A' },
      { key: 'derate', label: 'Derating', def: '20 %', unit: '%' },
    ],
    note: 'Runtime = capacity·(1 − derating) / average current. Derate for ageing, cold, self-discharge and the cut-off voltage (20–30 % is typical). Average a duty cycle as (Iactive·tactive + Isleep·tsleep) / period.',
    run: n => {
      const b = batteryLife(n.cap, n.i, n.derate)
      return [['Runtime', span(b.hours), 'main'], ['Hours', sig(b.hours)], ['Days', sig(b.days)], ['Usable capacity', eng(b.usable, 'Ah')]]
    },
  },
]

const load = <T,>(k: string, d: T): T => { try { const v = localStorage.getItem(k); return v === null ? d : JSON.parse(v) } catch { return d } }
const keep = (k: string, v: unknown) => { try { localStorage.setItem(k, JSON.stringify(v)) } catch { /* private mode */ } }
const matches = (q: string, c: Calc) => q.toLowerCase().split(/\s+/).filter(Boolean).every(w => `${c.label} ${c.tags}`.toLowerCase().includes(w))

/** Typed text → numbers and choices; `bad` holds fields that aren't numbers or are required and empty. */
function parse(calc: Calc, vals: Record<string, string>) {
  const n: Record<string, number> = {}, c: Record<string, string> = {}, bad = new Set<string>()
  for (const f of calc.fields) {
    const s = vals[f.key] ?? f.def
    if (f.choices) c[f.key] = f.choices.includes(s) ? s : f.def
    else if (!s.trim()) { if (!f.opt) bad.add(f.key) }
    else {
      const v = f.unit === 'mm' ? parseLength(s) : parseQty(s, f.unit)
      if (v === null) bad.add(f.key)
      else n[f.key] = v
    }
  }
  return { n, c, bad }
}

export function CalculatorsArea() {
  const [id, setId] = useState(() => load('scad.calc', CALCS[0].id))
  const [q, setQ] = useState('')
  const calc = CALCS.find(c => c.id === id) ?? CALCS[0]
  const hits = CALCS.filter(c => matches(q, c))
  const pick = (next: string) => { setId(next); keep('scad.calc', next) }
  const search = (s: string) => {
    setQ(s)
    const h = CALCS.filter(c => matches(s, c))
    if (h.length && !h.includes(calc)) pick(h[0].id)
  }
  return (
    <div class="calc">
      <div class="calc-pick">
        <input type="search" placeholder="Find…" aria-label="find a calculator" value={q} onInput={e => search(e.currentTarget.value)}
          onKeyDown={e => { if (e.key === 'Escape' && q) { e.stopPropagation(); search('') } }} />
        <select aria-label="calculator" value={calc.id} onChange={e => { pick(e.currentTarget.value); track(`calculators:${e.currentTarget.value}`) }}>
          {(hits.includes(calc) ? hits : [calc, ...hits]).map(c => <option key={c.id} value={c.id}>{c.label}</option>)}
        </select>
      </div>
      {!hits.length && <div class="dim small">No calculator matches “{q}”.</div>}
      <Calculator key={calc.id} calc={calc} />
    </div>
  )
}

/** The text Copy puts on the clipboard: the calculator, its inputs and its results. */
export function copyText(calc: Calc, vals: Record<string, string>, c: Record<string, string>, rows: Row[]) {
  // a bare number is in the field's unit, so the unit goes with it; typed units and prefixes stay as typed
  const inputs = calc.fields.map(f => {
    const v = f.choices ? c[f.key] : vals[f.key] ?? f.def
    return [f.label, v, v.trim() && !isNaN(Number(v)) ? f.unit : ''] as const
  }).filter(([, v]) => v.trim())
  return [calc.label, ...inputs.map(([l, v, u]) => `${l}: ${v}${u ? ` ${u}` : ''}`), '', ...rows.map(([l, v]) => `${l}: ${v}`)].join('\n')
}

function Calculator({ calc }: { calc: Calc }) {
  const key = `scad.calc.${calc.id}`
  // only strings: anything else in storage is someone else's or an older shape
  const [vals, setVals] = useState<Record<string, string>>(() => {
    const v: unknown = load(key, {})
    return v && typeof v === 'object' ? Object.fromEntries(Object.entries(v).filter(([, x]) => typeof x === 'string')) : {}
  })
  const set = (k: string, v: string) => { const next = { ...vals, [k]: v }; setVals(next); keep(key, next) }
  const { n, c, bad } = parse(calc, vals)
  let rows: Row[] = [], error = ''
  if (bad.size) error = `Check ${calc.fields.filter(f => bad.has(f.key)).map(f => f.label).join(', ')}: a number, optionally with a prefix and unit (4k7, 2.2 nF, 0.25 mm, 10 mil).`
  else try { rows = calc.run(n, c) } catch (e) { error = (e as Error).message }

  const copy = () => {
    track('calculators:copy')
    const out = copyText(calc, vals, c, rows)
    // the clipboard API is missing outside secure contexts: that throws before any promise exists
    Promise.resolve().then(() => navigator.clipboard.writeText(out)).then(() => flash('Result copied'), () => flash('Copying was blocked by the browser'))
  }
  const reset = () => { setVals({}); keep(key, {}); track('calculators:reset') }

  return (
    <div class="calc-body">
      <div class="calc-fields">
        {calc.fields.map(f => {
          const s = vals[f.key] ?? f.def, wrong = bad.has(f.key)
          return (
            <label key={f.key} class="calc-field">
              <span class="calc-label">{f.label}{f.opt && <span class="dim"> · optional</span>}</span>
              {f.choices
                ? <select value={c[f.key]} onChange={e => set(f.key, e.currentTarget.value)}>{f.choices.map(o => <option key={o} value={o}>{o}</option>)}</select>
                : <input value={s} class={wrong ? 'invalid' : ''} aria-invalid={wrong} spellcheck={false} autocomplete="off" placeholder={f.opt ? '—' : ''}
                  title={f.unit === 'mm' ? 'mm, or add a unit: 10 mil, 35 µm, 0.1 in' : 'a number, with a prefix if you like: 4k7, 2.2 n, 20 m (milli), 1 M (mega)'}
                  onInput={e => set(f.key, e.currentTarget.value)} />}
              <span class="calc-unit">{f.unit}</span>
            </label>
          )
        })}
      </div>
      {error ? <div class="calc-error">{error}</div> : (
        <table class="grid-table calc-out" aria-label="results">
          <tbody>{rows.map(([l, v, kind], i) => <tr key={i} class={kind ?? ''}><td>{l}</td><td>{v}</td></tr>)}</tbody>
        </table>
      )}
      <div class="calc-actions">
        <button onClick={copy} disabled={!!error} title="copy the inputs and results as text">Copy</button>
        <button onClick={reset} disabled={!Object.keys(vals).length} title="back to the example values">Reset</button>
      </div>
      <p class="dim small calc-note">{calc.note}</p>
    </div>
  )
}
