// Material table for the analysis engine. Handbook room-temperature values; printed
// plastics are bulk-resin figures (a 100 % infill print conducts ~10-30 % less across layers).

export type Material = {
  id: string
  label: string
  density: number    // g/cm³
  k: number          // thermal conductivity, W/m·K
  emissivity: number // total hemispherical, 0..1
  note: string
}

const m = (id: string, label: string, density: number, k: number, emissivity: number, note: string): Material =>
  ({ id, label, density, k, emissivity, note })

export const MATERIALS: Record<string, Material> = Object.fromEntries([
  m('pla', 'PLA', 1.24, 0.13, 0.92, 'softens ~55 °C: keep it away from anything warm'),
  m('petg', 'PETG', 1.27, 0.20, 0.90, 'Tg ~80 °C; default for printed structure'),
  m('abs', 'ABS', 1.04, 0.17, 0.90, 'Tg ~105 °C'),
  m('asa', 'ASA', 1.07, 0.17, 0.90, 'Tg ~100 °C, UV stable'),
  m('tpu', 'TPU 95A', 1.21, 0.20, 0.90, 'gaskets and seals'),
  m('pa12', 'Nylon PA12', 1.01, 0.25, 0.90, 'absorbs water; dry values'),
  m('pc', 'Polycarbonate (clear)', 1.20, 0.20, 0.90, 'lens/window; Tg ~145 °C'),
  m('aluminium_6061', 'Aluminium 6061-T6', 2.70, 167, 0.09,
    'bare machined ε≈0.09; anodised ε≈0.8, so anodise or paint a convecting heatsink'),
  m('aluminium_cast', 'Cast aluminium A380', 2.71, 96, 0.20, 'die-cast heatsinks'),
  m('copper', 'Copper C110', 8.96, 391, 0.05, 'polished; oxidised ε≈0.6'),
  m('brass', 'Brass C360', 8.50, 115, 0.10, 'heat-set inserts'),
  m('steel_304', 'Stainless 304', 8.00, 16.2, 0.30, 'screws'),
  m('fr4', 'FR-4', 1.85, 0.30, 0.90, 'through-plane; in-plane with copper pours is far higher'),
  // A 1.6 mm 2-layer board with 35 µm copper both sides: in-plane the copper carries the heat,
  // (2·35 µm·390 + 1.53 mm·0.3) / 1.6 mm ≈ 17 W/m·K for full pours; through-plane ≈ 0.3.
  // The voxel solver is isotropic, so take in-plane at ~55 % copper coverage (≈ 10): spreading
  // away from a hot part is what sets its temperature, while 1.6 mm at k = 0.3 is ~5e-3 m²K/W,
  // ~5 % of the 1/h ≈ 0.1 m²K/W convection that follows, so overstating it costs little.
  // ponytail: isotropic k. A board with little copper reads too cool (use 'fr4'), one with full
  // inner planes too hot; per-axis conductivity in solveThermal is the upgrade.
  m('pcb_fr4', 'PCB (FR-4, 2-layer copper)', 1.9, 10, 0.90, 'effective in-plane k with copper; see source comment'),
  // An aluminium-core star is ~1.5 mm of Al under a ~75 µm dielectric. A voxel is far thicker
  // than the dielectric, so the board is modelled as its core (k≈150, 5052/6061-class alloy).
  // The dielectric (k≈1-3 W/m·K) is a contact resistance ≈ t/k ≈ 4e-5 m²K/W: model it with
  // contactConductance ≈ 25 000 W/m²K if it matters.
  m('mcpcb', 'Aluminium-core PCB (star)', 2.70, 150, 0.90, 'core only, solder-mask ε; see source comment'),
  m('silicone_gel', 'Silicone gel (potting)', 0.97, 0.20, 0.90, 'optically clear potting gel'),
  m('thermal_paste', 'Thermal paste', 2.50, 3.0, 0.90, 'generic metal-oxide paste, 1-8 W/m·K range'),
].map(x => [x.id, x]))

/** A render finish for the 3D view's PBR look, assigned in code: material("brass") or part(name, color, "brass").
 *  Plain data (no three.js) so the evaluator can check names; `analysis` is the closest MATERIALS entry. */
export type Finish = {
  id: string; label: string
  color: string // sRGB hex; an explicit colour() or part colour replaces it
  roughness: number; metalness: number; opacity: number; clearcoat: number
  analysis: string; note: string
}

const fin = (id: string, label: string, color: string, roughness: number, metalness: number, opacity: number, clearcoat: number, analysis: string, note: string): Finish =>
  ({ id, label, color, roughness, metalness, opacity, clearcoat, analysis, note })

export const FINISHES: Record<string, Finish> = Object.fromEntries([
  fin('aluminium', 'Aluminium', '#c9ccd1', 0.3, 1, 1, 0, 'aluminium_6061', 'bare machined or bead-blasted; heatsinks, brackets'),
  fin('brass', 'Brass', '#c8a24a', 0.25, 1, 1, 0, 'brass', 'inserts, contacts, turned fittings'),
  fin('steel', 'Steel', '#a3a7ad', 0.35, 1, 1, 0, 'steel_304', 'screws, nuts, shafts; bought parts (vitamin()) default to it'),
  fin('plastic', 'Plastic', '#d4d1cb', 0.45, 0, 1, 0.15, 'petg', 'printed or moulded PETG/ABS; give it a colour'),
  // printed PLA is satin: smoother than rubber, so black keeps highlights that show its shape (same albedo floor as rubber)
  fin('pla_black', 'PLA black', '#303033', 0.4, 0, 1, 0.1, 'pla', 'printed PLA; softens ~55 °C'),
  fin('pla_white', 'PLA white', '#f0eee9', 0.45, 0, 1, 0.1, 'pla', 'printed PLA; softens ~55 °C'),
  // #333336 ≈ 0.03 linear, black rubber's albedo; darker, neutral tone mapping's toe flattens it to a silhouette
  fin('rubber', 'Rubber', '#333336', 0.9, 0, 1, 0, 'tpu', 'gaskets, O-rings, feet, grips'),
  fin('glass', 'Clear', '#eef5ff', 0.05, 0, 0.3, 1, 'pc', 'polycarbonate/acrylic windows and lenses; blended, not refracted'),
].map(x => [x.id, x]))
export const FINISH_IDS = Object.keys(FINISHES)

// Most specific first: "star_led_mount_holder" must stay plastic, so structural words beat "star";
// "mcpcb" contains "pcb", so the aluminium core comes before plain boards.
// guessMaterial tries the words last to first, so the noun wins: a lens_holder is a holder.
const RULES: [RegExp, string][] = [
  [/heat ?sink|sink|(?<![a-z])fins?(?![a-z])/, 'aluminium_6061'],
  [/lens|diffuser|window/, 'pc'],
  [/gasket|seal|o[-_ ]?ring/, 'tpu'],
  [/gel|potting/, 'silicone_gel'],
  [/paste|(?<![a-z])tim(?![a-z])/, 'thermal_paste'],
  [/holder|housing|mount|cap|case|bracket|shell|enclosure/, 'petg'],
  [/star|mcpcb/, 'mcpcb'],
  [/pcb|board/, 'pcb_fr4'],
]
// a board named after a star LED ("star_pcb") is the LED's aluminium-core board
const METAL_CORE = /star|mcpcb/

/** Printed plastics (filament), as opposed to metals, boards and gels. */
export const printable = (id: string) => !!MATERIALS[id] && MATERIALS[id].density < 2 && !['fr4', 'pcb_fr4', 'silicone_gel'].includes(id)

/** Best-guess material id from a part name; PETG when nothing matches. */
export function guessMaterial(partName: string): string {
  const n = partName.toLowerCase()
  for (const w of n.split(/[_\s-]+/).reverse()) {
    const hit = RULES.find(([re]) => re.test(w))
    if (hit) return hit[1] === 'pcb_fr4' && METAL_CORE.test(n) ? 'mcpcb' : hit[1]
  }
  return RULES.find(([re]) => re.test(n))?.[1] ?? 'petg' // multi-word patterns ("o-ring")
}
