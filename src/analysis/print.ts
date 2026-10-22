// FDM material and time estimate from a part's volume and surface area. Slicer-free and
// rough (±20 %): the shell is a skin of constant thickness under the whole surface, the
// rest is infill.

export type PrintOptions = {
  lineWidth?: number        // mm, default 0.45
  layer?: number            // mm, default 0.2
  walls?: number            // perimeters on side faces, default 3
  topBottom?: number        // solid layers on top/bottom faces, default 4
  infill?: number           // 0..1, default 0.2
  densityGPerCm3?: number   // default 1.27 (PETG)
  filamentDiameter?: number // mm, default 1.75
  speedMm3PerS?: number     // average volumetric rate incl. travel, default 12
  flatArea?: number         // mm² of top/bottom-facing surface; default a third of the area (box-like)
}

export type PrintEstimate = { grams: number; metres: number; minutes: number; shellMm3: number; infillMm3: number }

export function printEstimate(volumeMm3: number, surfaceMm2: number, o: PrintOptions = {}): PrintEstimate {
  const lw = o.lineWidth ?? 0.45, layer = o.layer ?? 0.2
  const flat = Math.min(o.flatArea ?? surfaceMm2 / 3, surfaceMm2)
  // perimeters under side faces, solid layers under flat ones; never more than the part
  const shell = Math.min(volumeMm3,
    (surfaceMm2 - flat) * (o.walls ?? 3) * lw + flat * (o.topBottom ?? 4) * layer)
  const infill = (o.infill ?? 0.2) * (volumeMm3 - shell)
  const plastic = shell + infill
  const r = (o.filamentDiameter ?? 1.75) / 2
  return {
    grams: plastic * (o.densityGPerCm3 ?? 1.27) * 1e-3,
    metres: plastic / (Math.PI * r * r) / 1000,
    minutes: plastic / (o.speedMm3PerS ?? 12) / 60,
    shellMm3: shell,
    infillMm3: infill,
  }
}
